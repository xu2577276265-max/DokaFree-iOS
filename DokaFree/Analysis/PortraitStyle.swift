import Foundation

/// Original, locally computed colour transforms. Each cube operates on
/// perceptual RGB. The image pipeline converts from/to linear light around it.
enum PortraitStyle: String, CaseIterable, Sendable, Identifiable {
    case classic, cream, flash, sunset, cinema, night
    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "原胶片"
        case .cream: return "奶油柔光"
        case .flash: return "CCD 闪感"
        case .sunset: return "落日暖棕"
        case .cinema: return "青橙电影"
        case .night: return "蓝调夜色"
        }
    }

    var caption: String {
        switch self {
        case .classic: return "保留胶片本身的色彩"
        case .cream: return "提亮中间调，柔化高光和阴影"
        case .flash: return "突出人物，压暗背景，闪光灯单独控制"
        case .sunset: return "琥珀色高光，温暖的棕色暗部"
        case .cinema: return "冷调阴影，保留暖色肤色"
        case .night: return "深蓝暗部，保留霓虹与灯光"
        }
    }

    static let dimension = 17
    private static let tables: [PortraitStyle: Data] = {
        var result = [PortraitStyle: Data]()
        let n = dimension
        for style in allCases where style != .classic {
            var values = [Float]()
            values.reserveCapacity(n * n * n * 4)
            let divisor = Double(n - 1)
            for b in 0..<n {
                for g in 0..<n {
                    for r in 0..<n {
                        let rgb = style.color(Double(r) / divisor, Double(g) / divisor, Double(b) / divisor)
                        values.append(Float(rgb.x))
                        values.append(Float(rgb.y))
                        values.append(Float(rgb.z))
                        values.append(1)
                    }
                }
            }
            result[style] = values.withUnsafeBytes { Data($0) }
        }
        return result
    }()
    var cube: Data? { Self.tables[self] }

    func color(_ r: Double, _ g: Double, _ b: Double) -> SIMD3<Double> {
        typealias RGB = SIMD3<Double>
        let base = RGB(r, g, b)
        if self == .classic { return base }
        let y = 0.299 * r + 0.587 * g + 0.114 * b
        let mid = 4 * y * (1 - y)
        let shade = (1 - y) * (1 - y)
        let bright = y * y
        // Restrict grading on warm mid-tones, independent of face detection.
        // Neutral highlights are kept close to white even at maximum strength.
        let warm = min(1.0, max(0.0, (r - b) * 5)) * min(1.0, max(0.0, (r - g + 0.02) * 8))
        let protect = warm * mid
        let tone: Double
        let saturation: Double
        let tint: RGB
        switch self {
        case .classic: return base
        case .cream:
            tone = 0.075 + 0.907 * y + 0.064 * mid
            saturation = 0.81 + 0.08 * protect
            tint = RGB(0.035, 0.006, -0.022) * mid + RGB(0.018, 0.008, 0.034) * shade
        case .flash:
            tone = y + (y - 0.41) * mid * 0.25 - shade * 0.032
            saturation = 1.15 - 0.14 * protect
            tint = RGB(-0.018, 0.009, 0.060) * (1 - y) + RGB(0.021, 0.0, 0.006) * mid
        case .sunset:
            tone = 0.045 + 0.931 * y + 0.015 * mid
            saturation = 0.99 - 0.08 * protect
            tint = RGB(0.097, 0.009, -0.113) * (mid * (1 - 0.55 * protect))
                + RGB(0.056, 0.004, -0.009) * shade + RGB(0.028, 0.005, -0.046) * bright
        case .cinema:
            tone = y + (y - 0.48) * 0.21 * mid + 0.025 * shade
            saturation = 0.86 + 0.18 * protect
            let teal = (shade + 0.46 * mid) * (1 - 0.88 * protect)
            tint = RGB(-0.096, 0.078, 0.104) * teal + RGB(0.058, 0, -0.044) * (mid * protect)
                + RGB(0.012, 0, -0.033) * bright
        case .night:
            tone = y - 0.071 * mid + 0.034 * protect
            saturation = 1.12 - 0.19 * protect
            let cool = (1 - bright) * (1 - 0.88 * protect)
            tint = RGB(-0.045, 0.002, 0.136) * cool + RGB(0.060, -0.035, 0.037) * mid
        }
        let adjusted = RGB(repeating: tone) + (base - RGB(repeating: y)) * saturation + tint
        // Soft shoulders maintain separation in very bright colour channels.
        func limit(_ v: Double) -> Double {
            if v <= 0.91 { return max(0, v) }
            return 0.91 + 0.09 * (1 - exp(-(v - 0.91) / 0.09))
        }
        return RGB(limit(adjusted.x), limit(adjusted.y), limit(adjusted.z))
    }
}

struct PortraitFinish: Equatable, Sendable {
    var style: PortraitStyle = .classic
    var strength: Double = 0.8
    static let classic = PortraitFinish()
    var amount: Double { style == .classic || !strength.isFinite ? 0 : min(1, max(0, strength)) }

    func applicable(to filterId: String) -> Self {
        if filterId == "natural" || FilmPreset.byId(filterId).params.mono { return .classic }
        return self
    }
}
