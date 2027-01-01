import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// All proposals address whole pixels of one upright original, never a
/// previously graded or cropped copy. No extrapolation or generated pixels.
struct PortraitCrop: Equatable, Identifiable, Sendable {
    enum Shape: String, Sendable {
        case vertical = "竖幅人像"
        case square = "方形构图"
    }
    let shape: Shape
    let pixels: CGRect
    var id: String { shape.rawValue }

    static func proposals(size: CGSize, faces: [PortraitFace], body: PortraitBody?) -> [PortraitCrop] {
        let w = size.width, h = size.height
        guard min(w, h) >= 120, w.isFinite, h.isFinite else { return [] }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let visible = faces.filter { unit.contains($0.box) && $0.box.height >= 0.025 && $0.box.width >= 0.015 }
        guard let lead = visible.max(by: { $0.box.height < $1.box.height }) else { return [] }
        let people = visible.filter { $0.box.height >= 0.4 * lead.box.height }
        let union = people.reduce(CGRect.null) { $0.union($1.box) }
        let full = people.count == 1 && (body?.hasBothAnkles == true || body?.silhouetteOnly == true)
        let preserveHeight = people.count > 1 || (!full && lead.box.height < 0.16)
        var safe = CGRect(x: union.minX - lead.box.width * 0.24,
                          y: union.minY - lead.box.height * 0.64,
                          width: union.width + lead.box.width * 0.48,
                          height: union.height + lead.box.height * 0.98)
        if full, let body {
            let padded = body.box.insetBy(dx: -0.04, dy: -body.box.height * 0.085)
            safe = safe.union(padded)
        }
        safe = safe.intersection(unit)
        if preserveHeight { safe.origin.y = 0; safe.size.height = 1 }
        let needed = CGRect(x: safe.minX * w, y: safe.minY * h, width: safe.width * w, height: safe.height * h).integral
        let frame = CGRect(origin: .zero, size: size)
        let aimX = (full ? safe.midX : union.midX) * w
        let aimY = (lead.eyes.map { CGFloat($0.y) } ?? lead.box.minY + lead.box.height * 0.4) * h
        var options = [PortraitCrop]()
        for shape in [Shape.vertical, Shape.square] {
            let xStep: CGFloat = shape == .vertical ? 3 : 1
            let yStep: CGFloat = shape == .vertical ? 4 : 1
            let maxCount = floor(min(w / xStep, h / yStep))
            let minCount = ceil(max(needed.width / xStep, needed.height / yStep))
            guard maxCount >= minCount else { continue }
            let faceFill: CGFloat = shape == .vertical ? 0.245 : 0.34
            let preferred = full ? safe.height * h * 1.05 : lead.box.height * h / faceFill
            // Never reduce a picture to a tiny face-sized patch.
            let count = min(maxCount, max(minCount, round(preferred / yStep), ceil(maxCount * 0.58)))
            let width = count * xStep, height = count * yStep
            let desiredY = full ? safe.midY * h - height / 2 : aimY - height * (shape == .vertical ? 0.30 : 0.37)
            let x = min(min(needed.minX, w - width), max(0, needed.maxX - width, round(aimX - width / 2)))
            let y = min(min(needed.minY, h - height), max(0, needed.maxY - height, round(desiredY)))
            let crop = CGRect(x: x, y: y, width: width, height: height)
            guard frame.contains(crop), crop.contains(needed), min(width, height) >= 100,
                  width * height < w * h * 0.97 else { continue }
            options.append(PortraitCrop(shape: shape, pixels: crop))
        }
        return options
    }
}
