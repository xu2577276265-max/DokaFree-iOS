import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A conservative last resort when Vision returns the very same distribution
/// for the photo and a control image. These are measured features, not object
/// names or a substitute for Apple's aesthetic model.
enum ImageFeatures {
    static let side = 96
    private static let count = side * side

    #if canImport(CoreGraphics)
    static func estimate(image: CGImage, faceArea: Double, text: String?) -> PhotoInsights? {
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let sample = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: 4 * side, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: info), let data = sample.data else { return nil }
        sample.interpolationQuality = .medium
        sample.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = withExtendedLifetime(sample) {
            Array(UnsafeRawBufferPointer(start: data, count: 4 * side * side))
        }
        return estimate(rgba: pixels, faceArea: faceArea, text: text)
    }
    #endif

    static func estimate(rgba: [UInt8], faceArea: Double, text: String?) -> PhotoInsights? {
        guard rgba.count == 4 * count else { return nil }
        var luminance = [Double](repeating: 0, count: count)
        var rim = [Bool](repeating: false, count: count)
        var warm = rim
        var sum = 0.0, squares = 0.0, edges = 0.0
        var dim = 0, clipped = 0, cool = 0, green = 0, warmCount = 0
        for i in 0..<count {
            let r = Double(rgba[4 * i]) / 255
            let g = Double(rgba[4 * i + 1]) / 255
            let b = Double(rgba[4 * i + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            luminance[i] = y
            sum += y
            squares += y * y
            if i % side != 0 { edges += abs(y - luminance[i - 1]) }
            if i >= side { edges += abs(y - luminance[i - side]) }
            if y < 0.25 { dim += 1 }
            if y < 0.04 || y > 0.96 { clipped += 1 }
            if b - r > 0.06 { cool += 1 }
            if g > max(r, b) + 0.018 { green += 1 }
            warm[i] = r - b > 0.12 && r - g > 0.055
            if warm[i] { warmCount += 1 }
            let low = min(r, g, b)
            rim[i] = low > 0.47 && max(r, g, b) - low < 0.32
        }
        let n = Double(count)
        let mean = sum / n
        let contrast = sqrt(max(0, squares / n - mean * mean))
        let detail = edges / Double(2 * side * (side - 1))
        // Downsampling blends point lights into the background. Look for
        // local brightness peaks relative to their surroundings, rather than
        // counting only pixels near white. A dark room alone is insufficient.
        let threshold = max(0.52, mean + 1.5 * contrast)
        var lights = 0, peaks = 0
        for y in 2..<(side - 2) {
            for x in 2..<(side - 2) {
                let i = y * side + x
                guard luminance[i] > threshold else { continue }
                lights += 1
                let vertical = luminance[i - 2 * side] + luminance[i + 2 * side]
                let horizontal = luminance[i - 2] + luminance[i + 2]
                if luminance[i] > (vertical + horizontal) * 0.25 + 0.1 { peaks += 1 }
            }
        }
        let upper = luminance.prefix(count / 3).reduce(0, +)
        let lower = luminance.suffix(count / 3).reduce(0, +)
        let bandDifference = abs(upper - lower) * 3 / n
        let face = faceArea.isFinite && faceArea >= 0.004
        let varied = contrast > 0.08 && detail > 0.006
        let scene: PhotoScene
        var features: [String] = []
        if face {
            scene = .portrait
            features.append("人脸")
        } else if varied && mean < 0.32 && dim * 5 > count * 2 &&
                    peaks > count / 200 && lights < count / 6 {
            scene = .night
            features.append("暗部点光")
        } else if varied && warmCount > count / 5 && enclosedMeal(rim: rim, warm: warm) {
            scene = .food
            features.append("浅色圆边")
        } else if varied && mean > 0.32 && bandDifference > 0.13 &&
                    (cool + green) > count / 7 && warmCount < count / 3 {
            scene = .landscape
            features.append("远近明暗分层")
        } else {
            scene = .unknown
        }
        if warmCount > count / 3 { features.append("暖色调") }
        if cool > count / 4 { features.append("冷色调") }
        if green > count / 12 { features.append("绿色区域") }
        if contrast > 0.205 { features.append("高对比") }
        if !varied { features.append("细节较少") }
        if features.isEmpty { features.append(mean > 0.6 ? "偏亮" : mean < 0.35 ? "偏暗" : "中间调") }

        // A technical estimate only. Penalize clipping and lack of texture.
        let exposure = max(0, 1 - 2 * abs(mean - 0.5)) * (1 - Double(clipped) / n)
        let points = exposure * 40 + min(1, contrast / 0.22) * 30 + min(1, detail / 0.055) * 30
        return PhotoInsights(aesthetics: .score(Int(points.rounded())), scene: scene,
                             tags: features, text: text, usesImageFeatures: true)
    }

    /// Require a compact warm area enclosed by a light, mostly neutral rim.
    /// Pure warmth, e.g. a sunset or a wooden tabletop, is not a meal signal.
    private static func enclosedMeal(rim: [Bool], warm: [Bool]) -> Bool {
        var seen = rim
        for i in rim.indices where rim[i] {
            if i % side > 0 { seen[i - 1] = true }
            if i % side < side - 1 { seen[i + 1] = true }
            if i >= side { seen[i - side] = true }
            if i < count - side { seen[i + side] = true }
        }
        var queue: [Int] = []
        for start in seen.indices where !seen[start] {
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            seen[start] = true
            var left = side, right = 0, top = side, bottom = 0, colored = 0, head = 0
            while head < queue.count {
                let i = queue[head], x = i % side, y = i / side
                head += 1
                if warm[i] { colored += 1 }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                for j in [i - side, i + side, i - 1, i + 1] where
                    seen.indices.contains(j) && !seen[j] && abs(j % side - x) <= 1 {
                    seen[j] = true
                    queue.append(j)
                }
            }
            let w = right - left + 1, h = bottom - top + 1
            let fill = Double(queue.count) / Double(w * h)
            if left > 0, top > 0, right < side - 1, bottom < side - 1,
               queue.count > count / 60, colored * 2 > queue.count,
               min(w, h) * 3 > max(w, h), (0.56...0.94).contains(fill) { return true }
        }
        return false
    }
}
