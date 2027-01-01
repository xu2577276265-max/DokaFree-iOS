import SwiftUI

struct AROverlayView: View {
    let state: CompositionState
    let showGrid: Bool
    let showAR: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !showAR || !state.locked)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let w = size.width
                let h = size.height

                // 1. Minimal Rule-of-Thirds Grid
                if showGrid {
                    var grid = Path()
                    grid.move(to: CGPoint(x: w / 3, y: 0))
                    grid.addLine(to: CGPoint(x: w / 3, y: h))
                    grid.move(to: CGPoint(x: w * 2 / 3, y: 0))
                    grid.addLine(to: CGPoint(x: w * 2 / 3, y: h))
                    grid.move(to: CGPoint(x: 0, y: h / 3))
                    grid.addLine(to: CGPoint(x: w, y: h / 3))
                    grid.move(to: CGPoint(x: 0, y: h * 2 / 3))
                    grid.addLine(to: CGPoint(x: w, y: h * 2 / 3))
                    ctx.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 0.75)
                }

                guard showAR else { return }

                let tx = CGFloat(state.target.x) * w
                let ty = CGFloat(state.target.y) * h
                let sx = CGFloat(state.subject.x) * w
                let sy = CGFloat(state.subject.y) * h
                let emerald = Color(red: 0.204, green: 0.827, blue: 0.600)
                let amber = Color(red: 0.984, green: 0.749, blue: 0.141)

                if state.hasSubject, let box = state.portraitBox {
                    // Short corner marks leave facial details and clothing unobscured.
                    let rect = CGRect(x: box.minX * w, y: box.minY * h, width: box.width * w, height: box.height * h)
                        .insetBy(dx: -5, dy: -5)
                        .intersection(CGRect(x: 4, y: 4, width: max(0, w - 8), height: max(0, h - 8)))
                    if !rect.isEmpty {
                        let length = min(14, min(rect.width, rect.height) * 0.22)
                        var corners = Path()
                        for dx: CGFloat in [-1, 1] {
                            for dy: CGFloat in [-1, 1] {
                                let x = dx > 0 ? rect.minX : rect.maxX
                                let y = dy > 0 ? rect.minY : rect.maxY
                                corners.move(to: CGPoint(x: x + dx * length, y: y))
                                corners.addLine(to: CGPoint(x: x, y: y))
                                corners.addLine(to: CGPoint(x: x, y: y + dy * length))
                            }
                        }
                        let outline = state.pinnedFace == nil ? Color.white.opacity(0.78) : amber
                        ctx.stroke(corners, with: .color(state.locked ? emerald : outline),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                    if state.portraitTracksEyes && !state.locked {
                        var eyeLine = Path()
                        for side: CGFloat in [-1, 1] {
                            eyeLine.move(to: CGPoint(x: tx + 29 * side, y: ty))
                            eyeLine.addLine(to: CGPoint(x: tx + 52 * side, y: ty))
                        }
                        ctx.stroke(eyeLine, with: .color(.white.opacity(0.8)), lineWidth: 1.3)
                    }
                }

                // 2. Center Horizon Level Indicator
                let cx = w * 0.5
                let cy = h * 0.5
                let halfLen = min(w, h) * 0.13

                var ticks = Path()
                ticks.move(to: CGPoint(x: cx - halfLen - 12, y: cy))
                ticks.addLine(to: CGPoint(x: cx - halfLen - 4, y: cy))
                ticks.move(to: CGPoint(x: cx + halfLen + 4, y: cy))
                ticks.addLine(to: CGPoint(x: cx + halfLen + 12, y: cy))
                ctx.stroke(ticks, with: .color(.white.opacity(0.32)), lineWidth: 1.5)

                var levelCtx = ctx
                levelCtx.translateBy(x: cx, y: cy)
                if state.portraitBox != nil && state.levelOk { levelCtx.opacity = 0.26 }
                levelCtx.rotate(by: .degrees(state.tiltDeg))
                var bar = Path()
                bar.move(to: CGPoint(x: -halfLen, y: 0))
                bar.addLine(to: CGPoint(x: halfLen, y: 0))
                levelCtx.stroke(
                    bar,
                    with: .color(state.levelOk ? emerald : .white.opacity(0.75)),
                    lineWidth: state.levelOk ? 2.2 : 1.5
                )

                // 3. Guidance Dashed Line
                let dist = hypot(tx - sx, ty - sy)
                if state.hasSubject && !state.locked && dist > 14 {
                    var guide = Path()
                    guide.move(to: CGPoint(x: sx, y: sy))
                    guide.addLine(to: CGPoint(x: tx, y: ty))
                    ctx.stroke(
                        guide,
                        with: .color(.white.opacity(0.55)),
                        style: StrokeStyle(lineWidth: 1.4, dash: [4, 5])
                    )
                }

                // 4. Subject Floating Dot
                if state.hasSubject {
                    let dotR: CGFloat = state.locked ? 4.5 : 5.5
                    let dotRect = CGRect(x: sx - dotR, y: sy - dotR, width: dotR * 2, height: dotR * 2)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(state.locked ? emerald : amber))
                }

                // 5. Doka Signature Floating Green Circle (绿圈)
                let pulse = CGFloat(sin(t * 4.5)) * 2
                let radius: CGFloat = state.locked ? (25 + pulse * 0.5) : 23

                if state.locked {
                    let haloR = radius + 6.5
                    let haloRect = CGRect(x: tx - haloR, y: ty - haloR, width: haloR * 2, height: haloR * 2)
                    ctx.stroke(Path(ellipseIn: haloRect), with: .color(emerald.opacity(0.32)), lineWidth: 3)
                }

                let ringRect = CGRect(x: tx - radius, y: ty - radius, width: radius * 2, height: radius * 2)
                let ring = Path(ellipseIn: ringRect)
                ctx.stroke(ring, with: .color(.black.opacity(0.28)), lineWidth: 4.5)
                if state.portraitBox != nil && !state.locked {
                    let colors = Gradient(colors: [amber, .pink, .cyan, amber])
                    ctx.stroke(ring, with: .conicGradient(colors, center: CGPoint(x: tx, y: ty)),
                               lineWidth: 2.6)
                } else {
                    ctx.stroke(ring, with: .color(state.locked ? emerald : .white.opacity(0.86)),
                               lineWidth: state.locked ? 2.6 : 1.8)
                }

                var cross = Path()
                let tick: CGFloat = 5
                cross.move(to: CGPoint(x: tx - radius - tick, y: ty))
                cross.addLine(to: CGPoint(x: tx - radius + 2, y: ty))
                cross.move(to: CGPoint(x: tx + radius - 2, y: ty))
                cross.addLine(to: CGPoint(x: tx + radius + tick, y: ty))
                cross.move(to: CGPoint(x: tx, y: ty - radius - tick))
                cross.addLine(to: CGPoint(x: tx, y: ty - radius + 2))
                cross.move(to: CGPoint(x: tx, y: ty + radius - 2))
                cross.addLine(to: CGPoint(x: tx, y: ty + radius + tick))
                ctx.stroke(cross, with: .color(state.locked ? emerald : .white.opacity(0.82)), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
    }
}
