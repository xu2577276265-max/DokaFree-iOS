import Foundation

/// Dampen landmark jitter relative to the current face rectangle. Camera
/// motion must move the point immediately, even if the eye offset is stable.
/// Keep neither images nor a previous shutter / eyelid decision.
struct PortraitEyeTrack {
    private var box: CGRect?
    private var offset: NormalizedPoint?

    mutating func update(_ sample: PortraitFace) -> PortraitFace {
        let rect = sample.box
        func missing() -> PortraitFace {
            PortraitFace(box: rect, eyes: nil)
        }
        guard let eyes = sample.eyes, rect.width > 0, rect.height > 0 else {
            self = Self()
            return missing()
        }
        let x = (eyes.x - Double(rect.minX)) / Double(rect.width)
        let y = (eyes.y - Double(rect.minY)) / Double(rect.height)
        guard (0.22...0.78).contains(x), (0.14...0.64).contains(y) else {
            self = Self()
            return missing()
        }
        var adjusted = NormalizedPoint(x: x, y: y)
        if let previous = box, let old = offset,
           rect.intersects(previous), (0.80...1.25).contains(rect.height / previous.height),
           (0.80...1.25).contains(rect.width / previous.width),
           hypot(rect.midX - previous.midX, rect.midY - previous.midY) < rect.height * 0.38 {
            // On a stationary face, an abrupt jump cannot establish that the
            // person's eyes are open. Reacquire instead of smoothing a miss.
            guard hypot(x - old.x, y - old.y) <= 0.16 else {
                self = Self()
                return missing()
            }
            adjusted = NormalizedPoint(x: old.x * 0.68 + x * 0.32, y: old.y * 0.68 + y * 0.32)
        }
        box = rect
        offset = adjusted
        let position = NormalizedPoint(x: Double(rect.minX) + adjusted.x * Double(rect.width),
                                       y: Double(rect.minY) + adjusted.y * Double(rect.height))
        return PortraitFace(box: rect, eyes: position, lids: sample.lids,
                            facing: sample.facing, headTilt: sample.headTilt)
    }
}

struct PortraitPlan: Equatable {
    var placement: PortraitPlacement
    var reason: String
    var obstacle = ""

    var title: String {
        switch placement {
        case .left: return "右侧留白"
        case .right: return "左侧留白"
        case .center: return "居中"
        case .automatic: return "自然取景"
        }
    }
}

/// Compare the amount of *visible* background retained on either side of
/// the face. Moving the camera and panning are different instructions: a
/// pole behind a face requires a physical side step and a new measurement.
struct PortraitPlanner {
    private var last: PortraitPlacement?
    private var contender: PortraitPlacement?
    private var votes = 0
    private var obstruction = 0

    mutating func plan(face: CGRect, hints: PoseHints, field: PortraitReadings,
                       others: [CGRect], preference: PortraitPlacement) -> PortraitPlan {
        let left = max(0, min(1, field.left)), right = max(0, min(1, field.right))
        let direction = max(-1, min(1, hints.facing * 2.5))
        let crowd = others.filter { $0.height > face.height * 0.35 &&
            abs($0.midY - face.midY) < max(0.16, face.height) }
        let byLeft = crowd.contains { $0.midX < face.midX }
        let byRight = crowd.contains { $0.midX >= face.midX }
        let difference = left - right + (byLeft ? 0.62 : 0) - (byRight ? 0.62 : 0)
        let bias = direction * 0.54 + difference * 0.90
        let x = Double(face.midX)
        let sideCost = face.width > 0.32 ? 0.36 : 0.13
        var choices: [(PortraitPlacement, Double)] = [(.center, abs(x - 0.5))]
        if face.width <= 0.46 {
            choices += [(.left, abs(x - 1.0 / 3) * 0.91 + sideCost - bias),
                        (.right, abs(x - 2.0 / 3) * 0.91 + sideCost + bias)]
        }
        let best = choices.min { $0.1 < $1.1 }!.0
        // Require repeated evidence before moving a settled target.
        if last == nil || !choices.contains(where: { $0.0 == last }) { last = best }
        if contender == best { votes = min(3, votes + 1) } else { contender = best; votes = 1 }
        if votes >= 3 { last = best }
        let effective = preference == .automatic ? last ?? best : preference
        let reason: String
        if preference != .automatic { reason = "按你选的位置取景" }
        else if effective == .center { reason = face.width > 0.32 ? "特写留出两侧轮廓" : "居中突出人物" }
        else if abs(difference) >= 0.25 && difference * (effective == .left ? 1 : -1) > 0 {
            reason = byLeft || byRight ? "给主角留白，减少路人干扰" : "让留白落在干净的一侧"
        } else if abs(direction) > 0.3 && direction * (effective == .left ? 1 : -1) > 0 {
            reason = "顺着脸的朝向留白"
        } else { reason = "保留人物旁的空间" }
        let tangent = crowd.contains { abs($0.midX - face.midX) < (face.width + $0.width) * 0.77 }
        obstruction = min(3, max(0, obstruction + (field.pole || tangent ? 1 : -1)))
        var obstacle = ""
        if obstruction >= 2 {
            let move = left <= right ? "左" : "右"
            obstacle = (tangent ? "人物重叠" : "头顶有竖线") + "，向" + move + "侧移一点"
        } else if left > 0.72 && right > 0.72 { obstacle = "背景较杂，试试靠近人物" }
        return PortraitPlan(placement: effective, reason: reason, obstacle: obstacle)
    }
}

/// A single noisy frame can stop an automatic shot immediately. A visible
/// warning needs confirmation, so it never flickers every time someone blinks.
struct PortraitReadiness {
    private var prior = ""
    private var repeats = 0

    mutating func apply(_ state: inout CompositionState, eyes: EyeState, reading: PortraitReadings,
                        rotation: Double?, validLevel: Bool, obstructed: Bool) {
        state.portraitLight = reading.light
        state.portraitClarity = reading.clarity
        state.portraitEyesOpen = eyes == .open
        state.portraitStill = validLevel && (rotation.map { $0.isFinite && $0 < 0.18 } ?? false)
        state.subjectClutter = obstructed
        let warning: String
        if eyes == .closed { warning = "可能眨眼了，等双眼睁开" }
        else if let clarity = reading.clarity, clarity < 0.14 { warning = "脸部偏糊，稳住并轻点对焦" }
        else if reading.clipped > 0.25 { warning = "脸部高光过亮，换个角度" }
        else if (reading.light ?? 1) < 0.105 { warning = "脸部太暗，试着面向光源" }
        else if (rotation ?? 0) > 0.36 { warning = "稳住手机再拍" }
        else if obstructed { warning = state.poseAdvice.isEmpty ? "先避开人物旁的干扰" : state.poseAdvice }
        else { warning = "" }
        if warning == prior { repeats = min(3, repeats + 1) } else { prior = warning; repeats = 1 }
        state.captureWarning = warning
        state.holdPortraitAlignment = state.locked && eyes == .closed && repeats == 1 &&
            !obstructed && reading.clipped <= 0.25 && (reading.clarity ?? 0) >= 0.20 &&
            (reading.light ?? 0) >= 0.105 && (rotation ?? 0) < 0.18
        if state.locked && !warning.isEmpty {
            state.locked = false
            state.score = min(state.score, 79)
            if state.holdPortraitAlignment { state.cue = "保持这个位置…" }
            else { state.cue = repeats >= 2 || obstructed ? warning : "稍等，检查人物清晰度" }
        }
    }
}

enum EyeState: Equatable, Sendable {
    case unknown, open, closed

    /// Lid separation perpendicular to the longest chord. Using a bounding
    /// box height instead would mistake a tilted, closed eye for an open one.
    static func aperture(_ points: [CGPoint], size: CGSize) -> Double? {
        guard points.count >= 5, size.width > 0, size.height > 0 else { return nil }
        let p = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        var first = p[0], dx: CGFloat = 0, dy: CGFloat = 0, best: CGFloat = 0
        for (i, a) in p.enumerated() {
            guard a.x.isFinite, a.y.isFinite else { return nil }
            for b in p.dropFirst(i + 1) {
                let u = a.x-b.x, v = a.y-b.y
                let length = u*u + v*v
                if length > best { best = length; dx = u; dy = v; first = a }
            }
        }
        guard best >= 25 else { return nil }
        var low: CGFloat = 0, high: CGFloat = 0
        for a in p {
            let height = (a.x-first.x)*dy - (a.y-first.y)*dx
            low = min(low, height)
            high = max(high, height)
        }
        let value = Double((high-low) / best)
        return value.isFinite && value <= 0.82 ? value : nil
    }

    static func judge(_ a: Double?, _ b: Double?) -> Self {
        guard let a, let b, a.isFinite, b.isFinite, min(a,b) >= 0, max(a,b) <= 0.82 else { return .unknown }
        if max(a,b) <= 0.16 || (min(a,b) <= 0.095 && max(a,b) >= 0.23) { return .closed }
        return min(a,b) >= 0.20 ? .open : .unknown
    }
}

struct PortraitLens {
    var tele: Double?
    var front = false
    var dim = false

    static func telephoto(wide: Double, factors: [Double], hasTelephoto: Bool) -> Double? {
        guard hasTelephoto, wide > 0, wide.isFinite else { return nil }
        return factors.map { $0 / wide }.first { $0.isFinite && $0 > 1.1 }
    }

    func allowed(_ steps: [Double], current: Double) -> [Double] {
        steps.filter { step in
            guard step >= 1, step <= 2.5 else { return false }
            if dim { return step == 1 }
            if front { return step <= 1.5 }
            return true
        }
    }
}
