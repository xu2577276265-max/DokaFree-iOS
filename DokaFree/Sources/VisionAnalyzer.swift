import CoreImage
import CoreMotion
import Foundation
import Vision

final class VisionAnalyzer: @unchecked Sendable {
    private let motionManager = CMMotionManager()
    private let queue = DispatchQueue(label: "com.dokafree.vision", qos: .userInitiated)
    #if targetEnvironment(simulator)
    private let ciContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
    #else
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    #endif

    // Only the Vision queue mutates tracking. A new session starts without
    // stale smoothing data, even if its predecessor is still cancelling.
    private final class Session {
        var photographerId: String?
        var subject: NormalizedPoint?
        var tilt: Double?
        var faceCount = 0
        var pin: PortraitPin?
        var placement: PortraitPlacement = .automatic
        var planner = PortraitPlanner()
        var readiness = PortraitReadiness()
        var eyeTrack = PortraitEyeTrack()
        var pose = PoseHints()
        var poseAt = -Double.infinity
        var retryEyesAfter = -Double.infinity
        var priorFace: CGRect?
    }

    // The source is immutable. Tracking stays on the serial queue and the
    // original completion is invoked exclusively on the main queue.
    private struct Frame: @unchecked Sendable {
        let session: Session
        let image: CIImage
        let photographerId: String
        let framing: PortraitFraming
        let sensorRoll: Double?
        let elevation: Double?
        let rotation: Double?
        let completion: (CompositionState) -> Void
    }

    // The camera's main, frame and Vision queues share only this gated state.
    private let gate = NSLock()
    private var session: Session?
    private var busy = false
    private var nextAnalysis = DispatchTime.now()
    private var activeRequest: VNRequest?

    deinit {
        motionManager.stopDeviceMotionUpdates()
    }

    // Start/stop are serialized by CameraManager on the main queue. Publish
    // the session only after startup and remove it before stopping motion.
    func startMotionUpdates() {
        guard gate.withLock({ session == nil }) else { return }
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
            motionManager.startDeviceMotionUpdates()
        }
        gate.withLock {
            session = Session()
            nextAnalysis = .now()
        }
    }

    func stopMotionUpdates() {
        let request = gate.withLock {
            session = nil
            return activeRequest
        }
        request?.cancel()
        motionManager.stopDeviceMotionUpdates()
    }

    func resetTracking(pin: CGRect? = nil, placement: PortraitPlacement = .automatic, delay: Double = 0) {
        let request = gate.withLock { () -> VNRequest? in
            guard session != nil else { return nil }
            let next = Session()
            if let pin { next.pin = PortraitPin(box: pin) }
            next.placement = placement
            session = next
            nextAnalysis = .now() + max(0, delay)
            return activeRequest
        }
        request?.cancel()
    }

    func analyzeIfReady(
        ciImage: CIImage,
        photographerId: String,
        framing: PortraitFraming = .half,
        frontCamera: Bool = false,
        completion: @escaping (CompositionState) -> Void
    ) {
        let accepted = gate.withLock { () -> Frame? in
            let now = DispatchTime.now()
            guard let session, !busy, now >= nextAnalysis else { return nil }
            busy = true
            let interval = photographerId == "romy" ? (framing == .full ? 230 : 155) : 100
            nextAnalysis = now + .milliseconds(interval)
            // Pull only when a frame is accepted. No per-sample main-queue callbacks.
            let motion = motionManager.deviceMotion.flatMap { reading -> CMDeviceMotion? in
                let age = ProcessInfo.processInfo.systemUptime - reading.timestamp
                return (-0.05...0.30).contains(age) ? reading : nil
            }
            let gravity = motion?.gravity
            let spin = motion.map { hypot(hypot($0.rotationRate.x, $0.rotationRate.y), $0.rotationRate.z) }
            let roll = gravity.flatMap { Self.roll(from: $0) }
            let elevation = gravity.map { asin(max(-1, min(1, $0.z))) * (frontCamera ? -180 : 180) / Double.pi }
            return Frame(session: session, image: ciImage, photographerId: photographerId, framing: framing,
                         sensorRoll: roll, elevation: elevation, rotation: spin, completion: completion)
        }
        guard let frame = accepted else { return }

        queue.async { [weak self] in
            guard let self else { return }
            let state = autoreleasepool { self.analyze(frame) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Keep at most one result queued while the UI is busy.
                let current = self.gate.withLock {
                    self.busy = false
                    return self.session === frame.session
                }
                if current { frame.completion(state) }
            }
        }
    }

    private static func roll(from gravity: CMAcceleration) -> Double? {
        // Gravity projected onto a nearly flat phone cannot define a stable roll.
        guard hypot(gravity.x, gravity.y) > 0.1 else { return nil }
        let degrees = atan2(gravity.x, -gravity.y) * 180 / .pi
        return abs(degrees) < 55 ? degrees : nil
    }

    // Separate requests so unsupported saliency or horizon detection cannot
    // discard a valid face. Never hold the gate while Vision is running.
    private func perform(_ request: VNRequest, on handler: VNImageRequestHandler,
                         for frame: Frame) -> Bool {
        let current = gate.withLock {
            guard session === frame.session else { return false }
            activeRequest = request
            return true
        }
        guard current else { return false }
        defer { gate.withLock { activeRequest = nil } }
        #if targetEnvironment(simulator)
        configureSimulatorVision(request)
        #endif
        do {
            try handler.perform([request])
            return true
        } catch {
            #if DEBUG && targetEnvironment(simulator)
            let failure = error as NSError
            print("Vision request failed", type(of: request), failure.domain, failure.code)
            #endif
            return false
        }
    }

    private func analyze(_ frame: Frame) -> CompositionState {
        let tracking = frame.session
        guard gate.withLock({ session === tracking }) else { return .initial }
        let extent = frame.image.extent
        guard !extent.isEmpty, !extent.isInfinite, !extent.isNull else {
            tracking.subject = nil
            return .initial
        }
        let portrait = frame.photographerId == "romy"
        let longEdge: CGFloat = portrait ? (frame.framing == .full ? 640 : 512) : 240
        let scale = min(1, longEdge / max(extent.width, extent.height))
        let small = frame.image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let stats = extractColorStats(from: small)
        #if targetEnvironment(simulator)
        guard let bitmap = ciContext.createCGImage(small, from: small.extent.integral) else { return .initial }
        let handler = makeVisionHandler(bitmap)
        #else
        let handler = VNImageRequestHandler(ciImage: small, options: [:])
        #endif

        // A covered lens or a near-uniform wall provides no position to track.
        let faceRequest = VNDetectFaceRectanglesRequest()
        let facesOK = stats.hasDetail && perform(faceRequest, on: handler, for: frame)
        if portrait {
            let detections = facesOK ? (faceRequest.results ?? []) : []
            let visible = detections.compactMap { face in PortraitVision.viewfinderBox(face).map { (face, $0) } }
            let boxes = visible.map { $0.1 }
            var subjects = detections
            if var pin = tracking.pin {
                let index = pin.match(boxes)
                tracking.pin = pin
                guard let index else {
                    // No fallback to another person's body, even in full-length mode.
                    tracking.subject = nil
                    tracking.priorFace = nil
                    tracking.readiness = PortraitReadiness()
                    tracking.eyeTrack = PortraitEyeTrack()
                    tracking.planner = PortraitPlanner()
                    var held = CompositionState.initial
                    held.scene = .portrait
                    held.detectedFaces = boxes
                    held.pinLost = pin.lost
                    held.cue = pin.lost ? "人物已离开，长按人脸重新选择" : "正在寻找选中的人…"
                    return held
                }
                subjects = [visible[index].0]
            }
            let now = ProcessInfo.processInfo.systemUptime
            let newBox = subjects.compactMap(PortraitVision.viewfinderBox).max { $0.height < $1.height }
            if let box = newBox, let prior = tracking.priorFace, box.intersects(prior) {
                // Same region. Reuse only the short-lived shoulder hints, not eyes.
            } else {
                tracking.planner = PortraitPlanner()
                tracking.readiness = PortraitReadiness()
                tracking.eyeTrack = PortraitEyeTrack()
                tracking.poseAt = -.infinity
                tracking.pose = PoseHints()
                tracking.subject = nil
            }
            tracking.priorFace = newBox
            let checkPose = frame.framing == .half && now - tracking.poseAt >= 0.75
            var measurements = PortraitVision.measure(
                faces: subjects, framing: frame.framing, imageSize: small.extent.size, includePose: checkPose
            ) { request in
                guard stats.hasDetail else { return false }
                #if targetEnvironment(simulator)
                if request is VNDetectFaceLandmarksRequest {
                    return self.perform(request, on: makeVisionHandler(bitmap), for: frame)
                }
                #endif
                return self.perform(request, on: handler, for: frame)
            }
            // When the detector can see the face but not its eyes, try a
            // larger sample of this same frame. Never borrow a previous blink
            // state or run an extra pass on every frame of a sustained miss.
            if frame.framing != .full || measurements.body?.hasBothAnkles == true,
               measurements.faces.count == 1, let face = measurements.faces.first,
               face.eyes == nil, face.box.height >= 0.10, now >= tracking.retryEyesAfter,
               gate.withLock({ session === tracking }) {
                let ratio = min(1, 768 / max(extent.width, extent.height))
                let detail = frame.image
                    .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
                if let bitmap = ciContext.createCGImage(detail, from: detail.extent.integral) {
                    let recovered = PortraitVision.checkedEyes {
                        PortraitVision.recoverEyes(for: face, imageSize: detail.extent.size) {
                            self.perform($0, on: makeVisionHandler(bitmap), for: frame)
                        }
                    }
                    if let recovered { measurements.faces[0] = recovered }
                    #if DEBUG && targetEnvironment(simulator)
                    print("Vision recheck", frame.framing.rawValue, recovered != nil)
                    #endif
                }
                tracking.retryEyesAfter = now + 0.45
            }
            if checkPose || frame.framing == .full {
                tracking.poseAt = now
                tracking.pose = measurements.body?.poseHints ?? PoseHints()
            }
            if measurements.faces.count == 1, let current = measurements.faces.first {
                measurements.faces[0] = tracking.eyeTrack.update(current)
            } else {
                tracking.eyeTrack = PortraitEyeTrack()
            }
            guard gate.withLock({ session === tracking }) else { return .initial }
            // For portraits use gravity instead of arbitrary lines in the background.
            let roll = frame.sensorRoll ?? 0
            let tilt = tracking.tilt.map { $0 + (roll - $0) * 0.42 } ?? roll
            tracking.tilt = tilt
            var field = PortraitReadings()
            var plan: PortraitPlan?
            var hint = tracking.pose
            let lead = measurements.faces.first
            if let face = lead, !measurements.faces.dropFirst().contains(where: { $0.box.height >= face.box.height * 0.40 }) {
                #if targetEnvironment(simulator)
                field = PortraitReadings.measure(bitmap, face: face.box)
                #else
                if let sample = ciContext.createCGImage(small, from: small.extent.integral) {
                    field = PortraitReadings.measure(sample, face: face.box)
                }
                #endif
                hint.facing = face.facing
                hint.headTilt = face.headTilt
                plan = tracking.planner.plan(face: face.box, hints: hint, field: field,
                                              others: boxes.filter { $0 != face.box },
                                              preference: tracking.placement)
            }
            var result = PortraitGuide.evaluate(faces: measurements.faces, body: measurements.body,
                                                framing: frame.framing, tiltDeg: tilt,
                                                elevationDeg: frame.elevation, placement: plan?.placement ?? tracking.placement)
            if let plan, let lead, result.portraitFaceCount == 1 {
                result.portraitPlan = plan.title
                result.planReason = plan.reason
                result.poseAdvice = plan.obstacle.isEmpty
                    ? hint.suggestion(framing: frame.framing, elevation: frame.elevation) : plan.obstacle
                tracking.readiness.apply(&result, eyes: lead.lids, reading: field,
                                         rotation: frame.rotation, validLevel: frame.sensorRoll != nil,
                                         obstructed: !plan.obstacle.isEmpty || hint.wristOnFace)
            } else if result.portraitFaceCount > 1 {
                result.portraitPlan = "合影居中"
                result.planReason = "保留每一张脸"
                result.poseAdvice = "让大家靠拢，前后错开半步"
            }
            result.detectedFaces = boxes
            result.pinnedFace = tracking.pin?.box
            if result.portraitTracksEyes {
                // The eye coordinates already used by the guide include
                // smoothing. Render the very same point that drove the cue.
                tracking.subject = nil
            } else if result.hasSubject {
                let point = result.subject
                if let previous = tracking.subject, tracking.faceCount == result.portraitFaceCount,
                   hypot(point.x - previous.x, point.y - previous.y) < 0.07 {
                    result.subject = NormalizedPoint(x: previous.x + (point.x - previous.x) * 0.6,
                                                     y: previous.y + (point.y - previous.y) * 0.6)
                }
                tracking.subject = result.subject
            } else {
                tracking.subject = nil
                if stats.hasDetail && !facesOK {
                    result.cue = "暂时无法识别人物，正在重试…"
                }
            }
            tracking.faceCount = result.portraitFaceCount
            return result
        }
        let face = facesOK ? faceRequest.results?.max {
            $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height
        } : nil

        var box = face?.boundingBox
        var saliencyOK = false
        if stats.hasDetail && box == nil {
            let request = VNGenerateAttentionBasedSaliencyImageRequest()
            saliencyOK = perform(request, on: handler, for: frame)
            if saliencyOK { box = request.results?.first?.salientObjects?.first?.boundingBox }
        }

        let horizon = VNDetectHorizonRequest()
        var tilt = frame.sensorRoll ?? 0
        if stats.hasDetail, perform(horizon, on: handler, for: frame),
           let result = horizon.results?.first, result.confidence > 0.35 {
            let degrees = Double(result.angle) * 180 / .pi
            if abs(degrees) < 28 {
                tilt = frame.sensorRoll.map { $0 * 0.7 + degrees * 0.3 } ?? degrees
            }
        }
        guard gate.withLock({ session === tracking }) else { return .initial }

        // Start smoothing at the observed position, not a synthetic center.
        if tracking.photographerId != frame.photographerId {
            tracking.photographerId = frame.photographerId
            tracking.subject = nil
        }
        let alpha = 0.30
        let smoothTilt = tracking.tilt.map { $0 + (tilt - $0) * alpha } ?? tilt
        tracking.tilt = smoothTilt
        var fill = 0.0
        if let box = box?.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)),
           !box.isEmpty, box.midX.isFinite, box.midY.isFinite,
           face != nil || box.width * box.height < 0.98 {
            // Vision coordinates start at the bottom left.
            let x = Double(box.midX)
            let y = 1 - Double(box.midY)
            let old = tracking.subject ?? NormalizedPoint(x: x, y: y)
            tracking.subject = NormalizedPoint(x: old.x + (x - old.x) * alpha,
                                               y: old.y + (y - old.y) * alpha)
            let width = Double(box.width)
            let height = Double(box.height)
            fill = min(0.9, face == nil ? max(width, height) : max(width * 1.5, height * 1.7))
        } else {
            tracking.subject = nil
        }

        var state = CompositionSolver.evaluate(CompositionInput(
            photographerId: frame.photographerId,
            subject: tracking.subject ?? NormalizedPoint(x: 0.5, y: 0.5),
            subjectFillRatio: fill,
            hasFace: face != nil && tracking.subject != nil,
            tiltDeg: smoothTilt,
            meanLuminance: stats.meanL,
            meanWarmth: stats.meanWarm,
            upperSkyRatio: stats.upperSkyRatio
        ))
        // Keep the level and target visible while looking for a subject.
        // The placeholder position must never trigger a lock or a haptic.
        state.hasSubject = tracking.subject != nil
        if !state.hasSubject {
            state.locked = false
            state.score = 0
            state.recommendedZoom = AIPhotographer.byId(frame.photographerId).preferredZoom
            state.cue = !stats.hasDetail || facesOK || saliencyOK
                ? "请把主体放入画面" : "暂时无法识别主体，正在重试…"
        }
        return state
    }

    private func extractColorStats(from image: CIImage) -> (
        meanL: Double, meanWarm: Double, upperSkyRatio: Double, hasDetail: Bool
    ) {
        let w = 32
        let h = 32
        let sx = CGFloat(w) / max(1, image.extent.width)
        let sy = CGFloat(h) / max(1, image.extent.height)
        let tiny = image
            .transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            ciContext.render(
                tiny, toBitmap: address, rowBytes: w * 4,
                bounds: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)),
                format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()
            )
        }

        var sumL = 0.0
        var minL = 1.0
        var maxL = 0.0
        var sumWarm = 0.0
        var skyCount = 0
        let total = w * h
        let upperRows = Int(Double(h) * 0.4)

        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                let r = Double(pixels[p]) / 255.0
                let g = Double(pixels[p + 1]) / 255.0
                let b = Double(pixels[p + 2]) / 255.0
                let l = 0.299 * r + 0.587 * g + 0.114 * b
                sumL += l
                minL = min(minL, l)
                maxL = max(maxL, l)
                sumWarm += (r - b)
                if y < upperRows && b > r + 0.08 && b > 0.35 && l > 0.35 {
                    skyCount += 1
                }
            }
        }
        return (
            sumL / Double(total),
            sumWarm / Double(total),
            Double(skyCount) / Double(max(1, upperRows * w)),
            maxL - minL >= 5.0 / 255.0
        )
    }
}
