import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// All positions are in the already oriented, cropped and mirrored preview.
struct PortraitReadings: Equatable {
    var left = 0.0
    var right = 0.0
    var pole = false
    var light: Double?
    var clarity: Double?
    var clipped = 0.0

    #if canImport(CoreGraphics)
    static func measure(_ image: CGImage, face: CGRect) -> Self {
        // Keep fine detail for the eyes, even in full-length portraits.
        let scale = min(1.0, 480.0 / Double(max(image.width, image.height)))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard w >= 20, h >= 20,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = ctx.data else { return Self() }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return withExtendedLifetime(ctx) {
            inspect(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h),
                    width: w, height: h, face: face)
        }
    }
    #endif

    /// The grayscale buffer starts at top left. Measure contrast outside the
    /// head separately from detail *inside* the face. Foreground clothing is
    /// not a useful indicator of a busy background.
    static func inspect(_ pixels: UnsafeBufferPointer<UInt8>, width w: Int, height h: Int,
                        face: CGRect) -> Self {
        var r = Self()
        guard (20...4096).contains(w), (20...4096).contains(h), pixels.count == w * h,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(face),
              face.width > 0.01, face.height > 0.01 else { return r }
        let fw = Double(face.width) * Double(w), fh = Double(face.height) * Double(h)
        let x = Int(face.midX * CGFloat(w)), y = Int(face.midY * CGFloat(h))
        let dx = Int(fw * 0.33), dy = Int(fh * 0.32)
        let x0 = max(1, x - dx), x1 = min(w - 2, x + dx)
        let y0 = max(1, y - dy), y1 = min(h - 2, y + dy)
        guard x1 > x0, y1 > y0 else { return r }
        var total = 0, hot = 0, edges = 0, laplace = 0, n = 0
        for j in y0...y1 {
            for i in x0...x1 {
                let p = j * w + i, l = Int(pixels[p])
                let a = Int(pixels[p-1]), b = Int(pixels[p+1])
                let c = Int(pixels[p-w]), d = Int(pixels[p+w])
                total += l
                hot += l > 245 ? 1 : 0
                edges += abs(a-b) + abs(c-d)
                laplace += min(110, abs(4*l - a - b - c - d))
                n += 1
            }
        }
        r.light = Double(total) / Double(n * 255)
        r.clipped = Double(hot) / Double(n)
        if min(fw, fh) >= 26 {
            // A ratio alone rewards sensor noise. Bound it by absolute detail.
            let sharp = Double(laplace) / Double(n)
            let ratio = Double(laplace) / Double(max(n * 6, edges))
            r.clarity = min(1, min(sharp / 9, ratio / 0.46))
        }
        let start = max(2, y - Int(1.05 * fh))
        let end = min(h - 3, y + Int(0.42 * fh))
        let margin = Int(fw * 0.78)
        func clutter(_ lo: Int, _ hi: Int) -> Double {
            guard hi - lo > w / 10, end > start else { return 0.45 }
            var sum = 0, count = 0
            for row in stride(from: start, through: end, by: 3) {
                for col in stride(from: lo, through: hi, by: 3) {
                    let p = row * w + col
                    let gx = abs(Int(pixels[p-2]) - Int(pixels[p+2]))
                    let gy = abs(Int(pixels[p-2*w]) - Int(pixels[p+2*w]))
                    sum += min(100, gx + gy) + (pixels[p] > 246 ? 24 : 0)
                    count += 1
                }
            }
            return min(1, Double(sum) / Double(max(1, count * 73)))
        }
        r.left = clutter(2, min(w - 3, x - margin))
        r.right = clutter(max(2, x + margin), w - 3)
        // Look for a narrow, persistent pair of contrasting vertical edges
        // above the crown. One horizontal horizon or hairline is insufficient.
        let top = max(0, y - Int(1.6 * fh)), bottom = y - Int(0.88 * fh)
        let radius = min(14, max(3, Int(0.14 * fw)))
        let reach = Int(0.30 * fw)
        if bottom - top >= 12, fw >= 18, x - reach >= radius, x + reach < w - radius {
            for col in (x - reach)...(x + reach) {
                var dark = 0, bright = 0
                for row in top..<bottom {
                    let p = row * w + col, l = Int(pixels[p])
                    let a = Int(pixels[p - radius]), b = Int(pixels[p + radius])
                    if min(a, b) - l > 50 { dark += 1 }
                    if l - max(a, b) > 50 { bright += 1 }
                }
                if max(dark, bright) * 5 >= (bottom - top) * 4 {
                    r.pole = true
                    break
                }
            }
        }
        return r
    }
}

struct PoseHints: Equatable, Sendable {
    var shoulderSlope: Double?
    var wristOnFace = false
    var edgeWrist = false
    var facing = 0.0
    var headTilt = 0.0

    func suggestion(framing: PortraitFraming, elevation: Double?) -> String {
        if wristOnFace { return "手挡到脸了，试试放低一点" }
        if edgeWrist { return "手腕贴边，稍退一步留出手部" }
        if let pitch = elevation, pitch.isFinite, abs(pitch) >= (framing == .full ? 7 : 12) {
            return pitch > 0 ? "机位略低，抬高手机并放平" : "机位略高，放低手机并放平"
        }
        if abs(headTilt) > 0.24 { return "头略偏，试试把下巴收回一点" }
        if let slope = shoulderSlope, abs(slope) > 0.19 {
            return slope > 0 ? "试着放松画面左侧的肩膀" : "试着放松画面右侧的肩膀"
        }
        if abs(facing) > 0.45 { return "脸稍微转回镜头，双眼更清楚" }
        if framing == .full { return "机位放到腰部附近，双脚前后错开" }
        if framing == .half { return "肩膀稍侧，镜头与胸口齐平" }
        return "镜头接近眼睛高度，放松下巴"
    }
}
