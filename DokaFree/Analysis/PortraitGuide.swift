import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum PortraitFraming: String, CaseIterable, Sendable {
    case closeUp = "特写"
    case half = "半身"
    case full = "全身"
}

enum PortraitPlacement: String, CaseIterable, Sendable {
    case automatic = "自动"
    case center = "居中"
    case left = "人物靠左"
    case right = "人物靠右"
}

/// Short-lived geometry only. Never build or store a face identity. A missed
/// detection suspends guidance instead of handing it over to a bystander.
struct PortraitPin {
    private(set) var box: CGRect
    private var velocity = CGPoint.zero
    private(set) var missed = 0
    var lost: Bool { missed >= 5 }

    init(box: CGRect) { self.box = box }

    static func touched(_ point: CGPoint, in boxes: [CGRect]) -> CGRect? {
        let candidates = boxes.filter {
            $0.width > 0 && $0.height > 0 &&
                $0.insetBy(dx: -min(0.028, $0.width * 0.25), dy: -min(0.024, $0.height * 0.2))
                    .contains(point)
        }
        return candidates.min {
            hypot($0.midX - point.x, $0.midY - point.y) < hypot($1.midX - point.x, $1.midY - point.y)
        }
    }

    func projected(from current: Double, to next: Double) -> CGRect? {
        guard current > 0, next > 0, current.isFinite, next.isFinite else { return nil }
        let scale = CGFloat(next / current)
        let nextBox = CGRect(x: 0.5 + (box.minX - 0.5) * scale, y: 0.5 + (box.minY - 0.5) * scale,
                             width: box.width * scale, height: box.height * scale)
        return CGRect(x: 0, y: 0, width: 1, height: 1).contains(nextBox) ? nextBox : nil
    }

    mutating func match(_ boxes: [CGRect]) -> Int? {
        guard !lost, box.width > 0, box.height > 0 else { return nil }
        let expected = box.offsetBy(dx: velocity.x, dy: velocity.y)
        let reach = max(0.043, min(0.135, box.height * 0.6))
        var ranked = [(index: Int, cost: CGFloat)]()
        for (index, candidate) in boxes.enumerated() {
            let scale = candidate.height / box.height
            let width = candidate.width / box.width
            let delta = hypot(candidate.midX - expected.midX, candidate.midY - expected.midY)
            guard (0.67...1.48).contains(scale), (0.56...1.65).contains(width), delta < reach else { continue }
            let cost = delta / reach + abs(1 - scale) * 0.72 + abs(1 - width) * 0.26
            ranked.append((index, cost))
        }
        ranked.sort { $0.cost < $1.cost }
        guard let best = ranked.first, best.cost <= 1.02,
              ranked.count == 1 || ranked[1].cost - best.cost > 0.17 else {
            missed += 1
            velocity = .zero
            return nil
        }
        let next = boxes[best.index]
        velocity = CGPoint(x: (next.midX - box.midX) * 0.60, y: (next.midY - box.midY) * 0.60)
        missed = 0
        box = next
        return best.index
    }
}

/// Top-left origin, relative to the visible camera crop. A missing landmark
/// is never replaced with a guessed eye position.
struct PortraitFace: Equatable, Sendable {
    let box: CGRect
    let eyes: NormalizedPoint?
    var lids: EyeState = .unknown
    var facing = 0.0
    var headTilt = 0.0
}

struct PortraitBody: Equatable, Sendable {
    let box: CGRect
    let hasBothAnkles: Bool
    var silhouetteOnly = false
    var poseHints = PoseHints()

    /// A whole-human rectangle can guide distance on platforms where pose
    /// estimation is unavailable. A contour is never evidence of two ankles.
    static func silhouette(_ box: CGRect, face: CGRect) -> PortraitBody? {
        guard box.height >= 0.32, box.width > 0.055, face.height > 0,
              box.minY > 0.005, box.maxY < 0.982, box.minX > 0.005, box.maxX < 0.995,
              box.contains(CGPoint(x: face.midX, y: face.midY)),
              face.midY <= box.minY + box.height * 0.24,
              box.height >= face.height * 5.2 else { return nil }
        return PortraitBody(box: box, hasBothAnkles: false, silhouetteOnly: true)
    }
}

enum PortraitGuide {
    private static let frame = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func evaluate(faces: [PortraitFace], body: PortraitBody?,
                  framing: PortraitFraming, tiltDeg: Double, elevationDeg: Double? = nil,
                  placement: PortraitPlacement = .automatic) -> CompositionState {
        var state = CompositionState.initial
        state.scene = .portrait
        state.tiltDeg = tiltDeg.isFinite ? min(180, max(-180, tiltDeg)) : 0
        state.levelOk = tiltDeg.isFinite && abs(tiltDeg) <= 2.5
        state.recommendedZoom = framing == .full ? 1 : 2
        let valid = faces.filter { usable($0.box) }
        let largest = valid.map { Double($0.box.height) }.max() ?? 0
        // Do not turn a bystander in the distance into part of the group.
        let subjects = valid.filter { Double($0.box.height) >= largest * 0.40 }
        let group = subjects.count > 1
        let faceBox = subjects.reduce(CGRect.null) { $0.union($1.box) }
        let pose = body.flatMap { usable($0.box) ? $0 : nil }
        state.portraitFaceCount = subjects.count
        let full = framing == .full
        state.portraitFeetVisible = full && pose?.hasBothAnkles == true
        state.portraitSilhouette = full && pose?.silhouetteOnly == true
        guard !subjects.isEmpty || (full && pose != nil) else {
            state.target = NormalizedPoint(x: 0.5, y: full ? 0.5 : 0.30)
            state.cue = full ? "请让人物从头到脚入镜" : "请让人脸进入画面"
            return state
        }

        state.hasSubject = true
        let bounds = full ? faceBox.union(pose?.box ?? .null) : faceBox
        let visible = frame.contains(bounds) ? bounds : bounds.intersection(frame)
        state.portraitBox = visible
        let center = NormalizedPoint(x: Double(visible.midX), y: Double(visible.midY))
        var point = center
        if !full, !group, let eyes = subjects.first?.eyes, eyes.x.isFinite, eyes.y.isFinite,
           eyes.x >= Double(visible.minX), eyes.x <= Double(visible.maxX),
           eyes.y >= Double(visible.minY), eyes.y <= Double(visible.maxY) {
            state.portraitTracksEyes = true
            point = eyes
        }
        state.subject = point

        // Reserve room above the detected face for the crown. A pose without
        // a face usually starts at a facial joint, so it needs extra headroom.
        let crown = subjects.map { Double($0.box.minY - $0.box.height * 0.22) }.min()
            ?? Double(bounds.minY - bounds.height * 0.09)
        let footLimit = 0.92
        let topLimit = 0.035
        let upper = point.y - crown + topLimit
        let lower = point.y + (full ? footLimit : 0.95) - Double(bounds.maxY)
        let idealY: Double
        if full {
            idealY = pose == nil ? 0.16 : 0.50
        } else if group {
            idealY = 0.33
        } else {
            idealY = (framing == .closeUp ? 0.35 : 0.28)
                + (state.portraitTracksEyes ? 0 : largest * 0.10)
        }
        let targetY = upper <= lower ? min(lower, max(upper, idealY)) : idealY
        let targetX = group ? 0.50 : horizontalTarget(for: point.x, width: Double(bounds.width), placement: placement)
        state.target = NormalizedPoint(x: targetX, y: min(0.94, max(0.06, targetY)))

        let dx = targetX - point.x
        let dy = state.target.y - point.y
        let distance = hypot(dx, dy)
        let edge = min(Double(bounds.minX), 1 - Double(bounds.maxX))
        let height = Double(bounds.height)
        let tooClose = full ? height > 0.85 : largest > (framing == .closeUp ? 0.56 : 0.35)
        let tooFar = full ? height < 0.57 : largest < (group ? 0.11 : framing == .closeUp ? 0.32 : 0.16)
        let name = group ? "合影" : state.portraitTracksEyes ? "双眼" : full ? "人物" : "人脸"

        // Show just the most important correction. All directions refer to
        // motion in the preview, including when the front camera is mirrored.
        if full && !state.portraitFeetVisible && !state.portraitSilhouette {
            state.cue = "拉远画面，让双脚入镜"
        } else if tooClose || upper > lower || bounds.width > 0.91 {
            state.cue = "拉远一点，给人物留空间"
        } else if full && Double(bounds.maxY) > footLimit {
            state.cue = "人物上移，给脚下留白"
        } else if crown < topLimit {
            state.cue = "人物下移，给头顶留白"
        } else if edge < 0.045 {
            state.cue = "靠边了，让人物往画面中间移"
        } else if tooFar {
            state.cue = group ? "拉近一点，突出合影" : "拉近一点，突出人物"
        } else if !state.levelOk {
            state.cue = "调平手机，对齐水平线"
        } else if let elevationDeg, elevationDeg.isFinite, abs(elevationDeg) > (full ? 12 : 20) {
            state.cue = elevationDeg > 0 ? "抬高机位，减少仰拍" : "放低机位，减少俯拍"
        } else if distance > 0.055 {
            let direction = abs(dx) >= abs(dy) ? (dx > 0 ? "右" : "左") : (dy > 0 ? "下" : "上")
            state.cue = "\(name)向\(direction)对齐圆圈"
        } else if full && group {
            // A single skeletal observation cannot certify everyone's feet.
            state.cue = "请确认每个人的双脚都已入镜"
        } else if state.portraitSilhouette {
            state.cue = "已框住人物，请确认鞋尖和脚下留白"
        } else {
            state.locked = true
            state.cue = "构图就绪，按下快门"
        }

        let levelPenalty = min(22, max(0, abs(state.tiltDeg) - 1) * 2)
        let scalePenalty = tooClose || tooFar ? 18.0 : 0.0
        let score = 100 - min(64, distance * 180) - levelPenalty - scalePenalty
        state.score = max(1, min(state.locked ? 100 : 83, Int(score.rounded())))
        if group || tooClose || edge < 0.045 { state.recommendedZoom = 1 }
        return state
    }

    private static func usable(_ rect: CGRect) -> Bool {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite,
              rect.size.height.isFinite, rect.size.width > 0, rect.size.height > 0,
              rect.width <= 1.2, rect.height <= 1.2 else { return false }
        let visible = rect.intersection(frame)
        return !visible.isNull && visible.width >= 0.015 && visible.height >= 0.025
    }

    private static func horizontalTarget(for x: Double, width: Double, placement: PortraitPlacement) -> Double {
        // Blend the centre and thirds rather than jumping a sixth of the
        // frame when a face crosses the boundary. Wide faces stay centred.
        let weight = min(1, max(0, (abs(x - 0.5) - 0.065) / 0.05))
        let offset = min(1.0 / 6, max(0, (0.88 - width) * 0.5))
        switch placement {
        case .center: return 0.5
        case .left: return 0.5 - offset
        case .right: return 0.5 + offset
        case .automatic: return 0.5 + (x < 0.5 ? -1 : 1) * offset * weight
        }
    }
}

/// React to sustained changes in framing, never to an isolated detection.
/// All inputs are relative to the visible crop; no capture session is needed.
struct PortraitZoom {
    private var requested: Double?
    private var since = 0.0
    private var last = -Double.infinity
    private var anchor = CGPoint.zero
    private var count = 0

    mutating func next(_ state: CompositionState, framing: PortraitFraming,
                       current: Double, steps: [Double], at now: TimeInterval,
                       lens: PortraitLens = PortraitLens()) -> Double? {
        // A green composition is a commitment to the current frame. A later
        // zoom must not move the target as the photographer presses the shutter.
        guard !state.locked, state.hasSubject, state.portraitFaceCount == 1, let box = state.portraitBox,
              box.height > 0, box.width > 0, current > 0, current.isFinite,
              abs(state.tiltDeg) < 12 else { self = PortraitZoom(); return nil }
        let full = framing == .full
        let ideal: Double = full ? 0.72 : framing == .half ? 0.235 : 0.415
        let height = Double(box.height)
        let missingFeet = full && !state.portraitFeetVisible && !state.portraitSilhouette
        let margin = full ? height * 0.06 : height * 0.22
        // Project the face, headroom and feet into the proposed centre crop.
        // Only enlarge when that crop has enough space on all four sides.
        let safe = lens.allowed(steps, current: current).filter { step in
            if step <= current { return true }
            let scale = step / current
            return !missingFeet && !state.portraitSilhouette &&
                (Double(box.minY) - margin - 0.5) * scale >= -0.46 &&
                (Double(box.maxY) - 0.5) * scale <= (full ? 0.41 : 0.45) &&
                max(0.5 - Double(box.minX), Double(box.maxX) - 0.5) * scale <= 0.44
        }
        let candidate: Double?
        if missingFeet || (lens.dim && current > 1.0) {
            candidate = safe.min()
        } else {
            func error(_ step: Double) -> Double { abs(height * step / current - ideal) }
            // Prefer a physical crossover (e.g. 2.5× on 12 Pro Max) or wide
            // over a digital crop only if both are close to the target size.
            func cost(_ step: Double) -> Double {
                let optical = step == 1 || lens.tele.map { abs(step - $0) < 0.05 } == true
                return error(step) - (optical && lens.tele != nil ? ideal * 0.08 : 0)
            }
            candidate = safe.min { cost($0) < cost($1) }.flatMap { step in
                guard error(current) - error(step) > ideal * 0.10,
                      error(current) > ideal * 0.20 else { return nil }
                return step
            }
        }
        guard let candidate, candidate != current else { self = PortraitZoom(); return nil }
        let center = CGPoint(x: box.midX, y: box.midY)
        if candidate != requested || now < last || now - last > 0.8 ||
            hypot(center.x - anchor.x, center.y - anchor.y) > 0.055 {
            requested = candidate
            since = now
            count = 0
            anchor = center
        }
        count += 1
        last = now
        guard count >= 3, now - since >= (missingFeet ? 0.9 : 0.45) else { return nil }
        self = PortraitZoom()
        return candidate
    }
}

struct PortraitVoice {
    private var previous = ""
    private var firstSeen = 0.0
    private var spoken = ""
    private var lastSpoken = -Double.infinity

    mutating func prompt(_ state: CompositionState, at now: TimeInterval) -> String? {
        guard state.hasSubject else { previous = ""; spoken = ""; return nil }
        if previous != state.cue {
            previous = state.cue
            firstSeen = now
        }
        guard state.locked || now - firstSeen >= 0.65,
              now - lastSpoken >= (state.locked ? 1.5 : 3.5),
              state.cue != spoken || (!state.locked && now - lastSpoken >= 12) else { return nil }
        spoken = state.cue
        lastSpoken = now
        return state.cue
    }
}
