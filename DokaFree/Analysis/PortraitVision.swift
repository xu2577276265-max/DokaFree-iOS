import Foundation
import Vision

/// Measurements refer to the already cropped, oriented viewfinder image.
/// Vision's image coordinates start at bottom left; the overlay starts at top left.
enum PortraitVision {
    private static let imageBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    private typealias Joint = VNHumanBodyPoseObservation.JointName

    /// A few simulated Vision backends vary the eye locations and even
    /// the blink classification on identical pixels. Verify using a second
    /// independent handler there. Camera devices only perform one pass.
    static func checkedEyes(_ read: () -> PortraitFace?) -> PortraitFace? {
        guard let first = read() else { return nil }
        #if targetEnvironment(simulator)
        guard let next = read(), agrees(first, next) else { return nil }
        #endif
        return first
    }

    static func agrees(_ first: PortraitFace, _ next: PortraitFace) -> Bool {
        guard first.box == next.box, let a = first.eyes, let b = next.eyes else { return false }
        // Allow rounding differences below 0.2% of the face size. No eye,
        // blink or direction estimate survives a disagreement.
        return abs(a.x - b.x) <= Double(first.box.width) * 0.002 &&
            abs(a.y - b.y) <= Double(first.box.height) * 0.002 &&
            first.lids == next.lids && abs(first.facing - next.facing) <= 0.01 &&
            abs(first.headTilt - next.headTilt) <= 0.01
    }

    static func viewfinderBox(_ face: VNFaceObservation) -> CGRect? {
        let rect = face.boundingBox
        guard face.confidence >= 0.45, rect.width > 0, rect.height > 0,
              rect.midX.isFinite, rect.midY.isFinite else { return nil }
        let box = CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
            .intersection(imageBounds)
        guard box.width >= 0.015, box.height >= 0.025 else { return nil }
        return box
    }

    static func measure(
        faces: [VNFaceObservation],
        framing: PortraitFraming,
        imageSize: CGSize = .zero,
        includePose: Bool = false,
        perform: (VNRequest) -> Bool
    ) -> (faces: [PortraitFace], body: PortraitBody?) {
        let visible = faces.compactMap { face -> (observation: VNFaceObservation, box: CGRect)? in
            guard let box = viewfinderBox(face) else { return nil }
            return (face, box)
        }.sorted { a, b in
            let lhs = a.box.width * a.box.height
            let rhs = b.box.width * b.box.height
            if lhs == rhs { return abs(a.box.midX - 0.5) < abs(b.box.midX - 0.5) }
            return lhs > rhs
        }

        var measured = visible.map { PortraitFace(box: $0.box, eyes: nil) }
        // Keep the landmark pass next to the original rectangle detector.
        // In particular, do not switch the same handler to a body model
        // between detecting a face and supplying it as landmark input.
        func readEyes() -> PortraitFace? {
            guard let primary = visible.first, primary.box.height >= 0.075,
                  !visible.dropFirst().contains(where: { $0.box.height >= primary.box.height * 0.40 })
            else { return nil }
            let landmarks = VNDetectFaceLandmarksRequest()
            landmarks.inputFaceObservations = [primary.observation]
            guard perform(landmarks), let face = landmarks.results?.first else { return nil }
            return eyeSample(face, inside: primary.box, imageSize: imageSize)
        }
        if framing != .full, let eyes = checkedEyes(readEyes) { measured[0] = eyes }
        var body: PortraitBody?
        if framing == .full || (includePose && visible.count == 1) {
            let pose = VNDetectHumanBodyPoseRequest()
            if perform(pose) {
                let candidates = (pose.results ?? []).compactMap {
                    bodyCandidate($0, primary: visible.first?.box)
                }
                body = candidates.max { $0.rank < $1.rank }?.body
            }
            if framing == .full, body?.hasBothAnkles != true, visible.count == 1,
               let face = visible.first?.box, face.height < 0.19 {
                let humans = VNDetectHumanRectanglesRequest()
                humans.upperBodyOnly = false
                if perform(humans), let results = humans.results {
                    let matching = results.compactMap { human -> PortraitBody? in
                        let b = human.boundingBox
                        let rect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                        return PortraitBody.silhouette(rect, face: face)
                    }
                    if matching.count == 1 { body = matching[0] }
                }
            }
            // Full length follows the body. Eyelids are relevant only once
            // the feet are in frame and a shutter decision becomes possible.
            if framing == .full, imageSize != .zero, body?.hasBothAnkles == true,
               let eyes = checkedEyes(readEyes) { measured[0] = eyes }
        }
        return (measured, body)
    }

    /// A combined face + landmark pass can recover a miss from the two-stage
    /// request. It must use this frame, without a cached eye or eyelid state.
    static func recoverEyes(for original: PortraitFace, imageSize: CGSize,
                            perform: (VNRequest) -> Bool) -> PortraitFace? {
        guard original.eyes == nil, original.box.height >= 0.10 else { return nil }
        let request = VNDetectFaceLandmarksRequest()
        guard perform(request), let results = request.results else { return nil }
        let matches = results.filter { observation in
            guard let box = viewfinderBox(observation) else { return false }
            let overlap = original.box.intersection(box)
            guard !overlap.isNull, !overlap.isEmpty else { return false }
            let area = overlap.width * overlap.height
            let union = box.width * box.height + original.box.width * original.box.height - area
            return area >= union * 0.6
        }
        guard matches.count == 1, let face = matches.first else { return nil }
        return eyeSample(face, inside: original.box, imageSize: imageSize)
    }

    private static func eyeSample(_ face: VNFaceObservation, inside box: CGRect,
                                  imageSize: CGSize) -> PortraitFace? {
        guard let eyes = eyeMidpoint(face), box.contains(eyes),
              let left = face.landmarks?.leftEye?.normalizedPoints,
              let right = face.landmarks?.rightEye?.normalizedPoints,
              let a = center(of: left), let b = center(of: right) else { return nil }
        var sample = PortraitFace(box: box, eyes: NormalizedPoint(x: Double(eyes.x), y: Double(eyes.y)))
        let size = CGSize(width: face.boundingBox.width * imageSize.width,
                          height: face.boundingBox.height * imageSize.height)
        sample.lids = EyeState.judge(EyeState.aperture(left, size: size), EyeState.aperture(right, size: size))
        let span = abs(b.x - a.x)
        if span > 0.12 {
            sample.headTilt = Double(abs(b.y-a.y) * size.height / max(1, span * size.width))
            if let nose = face.landmarks?.nose?.normalizedPoints, let tip = center(of: nose) {
                // Project the nose onto the eye axis to separate head roll
                // from face direction. No inference of gaze or identity.
                let dx = (b.x-a.x) * size.width, dy = (b.y-a.y) * size.height
                let vx = (tip.x - (a.x+b.x)*0.5) * size.width
                let vy = (tip.y - (a.y+b.y)*0.5) * size.height
                let amount = Double((vx*dx + vy*dy) / max(1, dx*dx + dy*dy))
                sample.facing = min(1, max(-1, dx > 0 ? amount : -amount))
            }
        }
        return sample
    }

    private static func eyeMidpoint(_ face: VNFaceObservation) -> CGPoint? {
        guard let landmarks = face.landmarks, let left = landmarks.leftEye,
              let right = landmarks.rightEye,
              let a = center(of: left.normalizedPoints),
              let b = center(of: right.normalizedPoints) else { return nil }
        // A profile may give two nearly overlapping eye regions.
        let separation = hypot(a.x - b.x, a.y - b.y)
        guard separation > 0.12, separation < 0.85 else { return nil }
        let box = face.boundingBox
        return CGPoint(x: box.minX + (a.x + b.x) * 0.5 * box.width,
                       y: 1 - (box.minY + (a.y + b.y) * 0.5 * box.height))
    }

    private static func center(of points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        var sum = CGPoint.zero
        for p in points {
            guard p.x.isFinite, p.y.isFinite else { return nil }
            sum.x += p.x
            sum.y += p.y
        }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// Each candidate is built from just one observation. Never borrow a
    /// missing ankle from a second person or combine their bounding boxes.
    private static func bodyCandidate(
        _ pose: VNHumanBodyPoseObservation, primary: CGRect?
    ) -> (body: PortraitBody, rank: CGFloat)? {
        guard let points = try? pose.recognizedPoints(.all) else { return nil }
        var joints: [Joint: CGPoint] = [:]
        for (name, point) in points {
            let threshold: Float = 0.3
            let xy = point.location
            guard point.confidence >= threshold, (0...1).contains(xy.x), (0...1).contains(xy.y) else { continue }
            joints[name] = CGPoint(x: xy.x, y: 1 - xy.y)
        }
        let torso: [Joint] = [.neck, .leftShoulder, .rightShoulder, .root, .leftHip, .rightHip]
        guard joints.count >= 4, torso.compactMap({ joints[$0] }).count >= 2 else { return nil }
        let head: [Joint] = [.nose, .leftEye, .rightEye, .leftEar, .rightEar]
        let anchor: CGPoint
        if let detected = center(of: head.compactMap { joints[$0] }) {
            anchor = detected
        } else if let primary, let neck = joints[.neck],
                  abs(neck.x - primary.midX) <= primary.width * 0.8,
                  neck.y >= primary.midY, neck.y <= primary.maxY + primary.height {
            // A small or turned face can lose all pose landmarks. Associate
            // only a neck directly under the independently detected face.
            anchor = CGPoint(x: primary.midX, y: primary.midY)
        } else { return nil }

        var minX = anchor.x, maxX = anchor.x, minY = anchor.y, maxY = anchor.y
        for point in joints.values {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard box.height >= 0.09, box.width > 0 else { return nil }
        let rank: CGFloat
        if let primary {
            // Prefer the head closest to the detected face even if a bystander
            // occupies more of the frame or has more visible joints.
            let dx = (anchor.x - primary.midX) / primary.width
            let dy = (anchor.y - primary.midY) / primary.height
            let distance = hypot(dx, dy)
            guard distance <= 0.8 else { return nil }
            rank = 1 - distance
        } else {
            rank = box.height - 0.35 * abs(box.midX - 0.5)
        }
        func ankleVisible(_ ankle: Joint, knee: Joint) -> Bool {
            guard let point = joints[ankle], let detection = points[ankle] else { return false }
            if detection.confidence >= 0.4 { return true }
            guard let bend = joints[knee] else { return false }
            let drop = (point.y - bend.y) / box.height
            return (0.08...0.42).contains(drop) && abs(point.x - bend.x) < box.width * 0.65
        }
        let hasBothAnkles = ankleVisible(.leftAnkle, knee: .leftKnee)
            && ankleVisible(.rightAnkle, knee: .rightKnee)
        var body = PortraitBody(box: box, hasBothAnkles: hasBothAnkles)
        if let a = joints[.leftShoulder], let b = joints[.rightShoulder], abs(a.x-b.x) > 0.11 {
            body.poseHints.shoulderSlope = Double((b.y - a.y) / (b.x - a.x))
        }
        for wrist in [Joint.leftWrist, Joint.rightWrist] {
            guard let p = joints[wrist], let score = points[wrist]?.confidence, score > 0.45 else { continue }
            if let primary, primary.insetBy(dx: primary.width*0.08, dy: 0).contains(p) {
                body.poseHints.wristOnFace = true
            }
            if p.x < 0.03 || p.x > 0.97 || p.y > 0.975 { body.poseHints.edgeWrist = true }
        }
        return (body, rank)
    }
}
