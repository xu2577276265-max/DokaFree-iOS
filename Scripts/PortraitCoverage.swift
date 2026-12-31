// Sweep camera geometry without requiring a sensor, GPU, network or photos.
import Foundation

@main
enum PortraitCoverage {
    // Compare edges directly. Reconstructing an intersection's width can
    // lose a bit of precision even for a rectangle far inside the crop.
    static func contains(_ bounds: CGRect, _ box: CGRect) -> Bool {
        bounds.minX <= box.minX && bounds.minY <= box.minY &&
        bounds.maxX >= box.maxX && bounds.maxY >= box.maxY
    }

    static func check(_ condition: Bool, _ context: @autoclosure () -> String) {
        if !condition {
            print("::error::Romy coverage failed:", context())
            exit(1)
        }
    }

    static func main() {
        var covered = 0, locked = 0, enlarged = 0, reduced = 0
        var kinds = Set<String>()
        let heights = [0.047, 0.083, 0.137, 0.191, 0.239, 0.341, 0.413, 0.551, 0.639, 0.741, 0.847, 0.961]
        let directions: [(roll: Double, elevation: Double)] = [(0,0), (-6,0), (7,0), (0,-25), (0,26)]
        let devices: [[Double]] = [[1], [1,2], [0.5,1,1.5,2,2.5,3]]
        for framing in PortraitFraming.allCases {
            let full = framing == .full
            for h in heights {
                let width = h * (full ? 0.36 : 0.83)
                for ix in 0...12 {
                    for iy in 0...12 {
                        let x = (1 - width) * Double(ix) / 12
                        let y = (1 - h) * Double(iy) / 12
                        let region = CGRect(x: x, y: y, width: width, height: h)
                        let rect = full ? CGRect(x: region.midX - width / 5, y: y,
                                                 width: width * 0.4, height: h * 0.15) : region
                        let face = PortraitFace(box: rect, eyes: nil)
                        let body = full ? PortraitBody(box: region, hasBothAnkles: true) : nil
                        for d in directions {
                            let s = PortraitGuide.evaluate(faces: [face], body: body, framing: framing,
                                                           tiltDeg: d.roll, elevationDeg: d.elevation)
                            covered += 1
                            check((0...100).contains(s.score) && (0...1).contains(s.target.x)
                                  && (0...1).contains(s.target.y) && !s.cue.isEmpty,
                                  "Unusable guidance for \(framing) \(region)")
                            if s.locked {
                                locked += 1
                                kinds.insert(framing.rawValue)
                                check(s.hasSubject && s.levelOk && d.roll == 0 && d.elevation == 0,
                                      "Locked through tilt for \(framing) \(region)")
                                check(region.minX >= 0.045 - 1e-6 && region.maxX <= 0.955 + 1e-6,
                                      "Locked against side edge for \(framing) \(region)")
                                check(!full || (s.portraitFeetVisible && region.maxY <= 0.920001),
                                      "Full body without margin for \(region)")
                            }
                            for steps in devices {
                                for current in steps {
                                    var plan = PortraitZoom()
                                    // Two very widely spaced samples must not zoom.
                                    for t in [0.0, 0.5] {
                                        check(plan.next(s, framing: framing, current: current,
                                                        steps: steps, at: t) == nil, "Premature zoom")
                                    }
                                    guard let target = plan.next(s, framing: framing, current: current,
                                                                steps: steps, at: 0.7) else { continue }
                                    check(!s.locked && s.portraitFaceCount == 1 && target != current &&
                                          steps.contains(target) && (1...2.5).contains(target),
                                          "Invalid step \(current) to \(target), \(steps)")
                                    if target < current { reduced += 1; continue }
                                    enlarged += 1
                                    let k = target / current
                                    let crop = CGRect(x: 0.5 - 0.5 / k, y: 0.5 - 0.5 / k, width: 1 / k, height: 1 / k)
                                    check(contains(CGRect(x: 0, y: 0, width: 1, height: 1), crop)
                                          && contains(crop, region),
                                          "Zoom cut off subject \(framing) \(region) \(crop)")
                                    check(region.minY - rect.height * 0.22 > crop.minY &&
                                          (!full || crop.maxY - region.maxY > 0.07 / k),
                                          "Zoom cut off crown or feet \(framing) \(region) \(crop)")
                                }
                            }
                        }
                    }
                }
            }
        }
        check(kinds.count == 3 && enlarged > 0 && reduced > 0, "No coverage for one of the expected actions")
        print("Romy geometry cases", covered, "ready", locked, "zoom in", enlarged, "zoom out", reduced)
    }
}
