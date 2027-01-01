import Foundation

/// Explicit, one-use consent. No timer is allowed to fire the camera; a
/// recent qualifying Vision observation must finish the countdown.
struct PortraitTrigger {
    enum Step: Equatable {
        case waiting(String), countdown(Int), fire, expired, off
    }

    private var deadline: TimeInterval?
    private var start: TimeInterval?
    private var previous: TimeInterval?
    private var anchor: CGRect?
    private var lastFace: CGRect?
    private var frames = 0
    private var seen = false
    var armed: Bool { deadline != nil }

    mutating func arm(at now: TimeInterval) {
        self = Self()
        if now.isFinite { deadline = now + 20 }
    }

    mutating func restart() {
        start = nil
        previous = nil
        frames = 0
        anchor = nil
        lastFace = nil
    }

    mutating func update(_ state: CompositionState, at now: TimeInterval, fresh: Bool, focusing: Bool) -> Step {
        guard let deadline else { return .off }
        guard now.isFinite, now < deadline, now >= deadline - 20 else {
            self = Self()
            return .expired
        }
        // A pin affects framing only. It must never hide a second person from
        // the opt-in shutter. Do not transfer consent across a jump in position.
        let face = state.detectedFaces.first
        let jumped = lastFace.map { prior in
            guard let face else { return true }
            return !face.intersects(prior) || face.height > prior.height * 1.8 || prior.height > face.height * 1.8
        } ?? false
        if state.pinLost || state.portraitFaceCount > 1 || state.detectedFaces.count > 1 ||
            jumped || (seen && (!state.hasSubject || state.portraitFaceCount != 1)) {
            self = Self()
            return .expired
        }
        if state.hasSubject && state.portraitFaceCount == 1 { seen = true }
        lastFace = face
        guard fresh, state.hasSubject, state.portraitFaceCount == 1,
              let face, face.width > 0, face.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(face),
              state.locked, state.levelOk, state.portraitStill, !state.portraitSilhouette,
              state.captureWarning.isEmpty, !state.subjectClutter, !focusing,
              state.portraitEyesOpen, let clarity = state.portraitClarity, (0.20...1).contains(clarity),
              let box = state.portraitBox, box.width > 0, box.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(box) else {
            restart()
            lastFace = face
            if !state.locked { return .waiting(state.cue) }
            if !state.captureWarning.isEmpty { return .waiting(state.captureWarning) }
            if state.subjectClutter { return .waiting(state.poseAdvice) }
            if !state.portraitStill || !fresh { return .waiting("请稳住手机") }
            if focusing { return .waiting("等待镜头合焦") }
            if !state.portraitEyesOpen { return .waiting("看清双眼后再拍，可手动拍") }
            return .waiting("靠近一点或轻点对焦")
        }
        let stable = anchor.map {
            hypot(box.midX - $0.midX, box.midY - $0.midY) <= 0.022 &&
            abs(box.height - $0.height) <= $0.height * 0.09
        } ?? false
        if !stable || previous.map({ now < $0 || now - $0 > 0.56 }) != false {
            anchor = box
            start = now
            frames = 0
        }
        if now != previous { frames += 1 }
        previous = now
        let elapsed = now - (start ?? now)
        guard elapsed >= 1.6, frames >= 5 else { return .countdown(elapsed < 0.8 ? 2 : 1) }
        self = Self()
        return .fire
    }
}

struct PortraitTake: Equatable {
    var subject = false
    var eyes: EyeState = .unknown
    var clarity: Double?
    var light: Double?
    var quality: Double?
    var clipped = 0.0
    var deviation = 0.0

    private func unit(_ n: Double?, _ fallback: Double) -> Double {
        guard let n, n.isFinite else { return fallback }
        return min(1, max(0, n))
    }
    var rank: Double {
        guard subject else { return -1 }
        let detail = unit(clarity, 0.32)
        let measured = unit(quality, 0.45)
        let luminance = unit(light, 0.5)
        let exposure = 1 - min(1, abs(luminance - 0.52) * 1.7 + unit(clipped, 0) * 2)
        let eyeBonus = eyes == .closed ? -0.85 : (eyes == .open ? 0.15 : 0)
        return 0.39 * measured + 0.31 * detail + 0.15 * exposure + eyeBonus
            - 0.12 * unit(deviation, 1) - (detail < 0.14 ? 0.25 : 0)
    }
    var note: String {
        if !subject { return "未确认主角" }
        if eyes == .closed { return "可能眨眼" }
        if (clarity ?? 1) < 0.14 { return "脸部偏糊" }
        if clipped > 0.25 { return "高光较亮" }
        if (light ?? 1) < 0.16 { return "脸部偏暗" }
        if eyes == .open { return "双眼清楚" }
        return quality == nil ? "按细节比较" : "按人脸质量比较"
    }

    /// Keep the first usable photo on ties or if Vision sees no matching
    /// face. Compare consecutive photos of the same subject only.
    static func winner(_ takes: [Self]) -> Int? {
        guard !takes.isEmpty else { return nil }
        return takes.indices.dropFirst().reduce(0) { i, j in
            if takes[i].subject != takes[j].subject { return takes[i].subject ? i : j }
            return takes[j].rank > takes[i].rank + 0.001 ? j : i
        }
    }

    static func count(enabled: Bool, romy: Bool, flashOff: Bool, constrained: Bool) -> Int {
        enabled && romy && flashOff && !constrained ? 3 : 1
    }
}
