// Compares built-in Vision execution paths on the same public fixtures.
// This command-line probe is never compiled into the camera or shipped in its IPA.
import Foundation
import Vision
import CoreImage
import CoreML
import Metal

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let software = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
let options: [VNImageOption: Any] = [.ciContext: software]
print("Runtime", ProcessInfo.processInfo.operatingSystemVersionString, "GPU", MTLCreateSystemDefaultDevice()?.name ?? "none")

func run(_ request: VNRequest, handler: VNImageRequestHandler, cpu: Bool) -> Bool {
    do {
        if cpu {
            for (stage, devices) in try request.supportedComputeStageDevices {
                for device in devices {
                    guard case .cpu = device else { continue }
                    request.setComputeDevice(device, for: stage)
                    break
                }
            }
        }
        try handler.perform([request])
        return true
    } catch {
        print("Request unavailable", type(of: request), error.localizedDescription)
        return false
    }
}

func check(_ file: String) {
    let url = root.appendingPathComponent(file)
    guard let image = CIImage(contentsOf: url),
          let raster = software.createCGImage(image, from: image.extent, format: .BGRA8,
                                              colorSpace: CGColorSpaceCreateDeviceRGB()) else {
        print("Missing input", file)
        return
    }
    for path in ["file", "cg", "ci", "cg-cpu", "ci-cpu"] {
        let cpu = path.hasSuffix("-cpu")
        let handler: VNImageRequestHandler
        if path == "file" {
            handler = VNImageRequestHandler(url: url, options: [:])
        } else if path.hasPrefix("ci") {
            handler = VNImageRequestHandler(ciImage: image, options: options)
        } else {
            handler = VNImageRequestHandler(cgImage: raster, options: options)
        }
        if file == "standing.jpg" || file == "portrait.png" {
            let pose = VNDetectHumanBodyPoseRequest()
            if run(pose, handler: handler, cpu: cpu) {
                print("POSE", file, path, pose.results?.count ?? 0)
                if let p = pose.results?.first, let all = try? p.recognizedPoints(.all) {
                    print("JOINTS", all.map { "\($0.key.rawValue)=\($0.value.confidence)" }.sorted().joined(separator: " "))
                }
            }
            let rectangle = VNDetectHumanRectanglesRequest()
            rectangle.upperBodyOnly = false
            if run(rectangle, handler: handler, cpu: cpu) {
                print("HUMAN", file, path, rectangle.results?.first?.boundingBox as Any)
            }
            continue
        }
        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        if run(aesthetics, handler: handler, cpu: cpu) {
            print("AESTHETICS", file, path, aesthetics.results?.first?.overallScore as Any)
        }
        for revision in VNClassifyImageRequest.supportedRevisions {
            let classification = VNClassifyImageRequest()
            classification.revision = revision
            if run(classification, handler: handler, cpu: cpu) {
                let top = (classification.results ?? []).prefix(5).map { "\($0.identifier)=\($0.confidence)" }
                print("CLASSIFIER", file, path, revision, top.joined(separator: " "))
            }
        }
    }
}

// Repeated measurements of identical pixels must not send the operator in
// different directions. Probe every available Vision revision without changing
// the phone's defaults. This runner has access only to the public test image.
func checkEyeRepeatability() {
    guard let input = CIImage(contentsOf: root.appendingPathComponent("portrait.png")) else { return }
    let ratio = 512 / input.extent.height
    let source = input.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
    let rect = CGRect(x: source.extent.midX - 192, y: source.extent.midY - 256, width: 384, height: 512)
    guard let pixels = software.createCGImage(source, from: rect, format: .BGRA8,
                                              colorSpace: CGColorSpaceCreateDeviceRGB()) else { return }
    let revisions = VNDetectFaceLandmarksRequest.supportedRevisions
    let current = VNDetectFaceLandmarksRequest.defaultRevision
    print("Eye probe revisions", Array(revisions), "default", current)
    for revision in [current] + Array(revisions).filter({ $0 != current }) {
        for mode in ["boxes", "independent"] {
            var samples: [CGPoint] = []
            var spans: [CGFloat] = []
            var gaps: [CGFloat] = []
            for _ in 0..<16 {
                autoreleasepool {
                    let handler = VNImageRequestHandler(cgImage: pixels, options: [:])
                    let request = VNDetectFaceLandmarksRequest()
                    request.revision = revision
                    if mode == "boxes" {
                        let faces = VNDetectFaceRectanglesRequest()
                        guard run(faces, handler: handler, cpu: true), let face = faces.results?.first else { return }
                        request.inputFaceObservations = [face]
                    }
                    guard run(request, handler: handler, cpu: true),
                          let face = request.results?.first,
                          let a = face.landmarks?.leftEye?.normalizedPoints, !a.isEmpty,
                          let b = face.landmarks?.rightEye?.normalizedPoints, !b.isEmpty,
                          (a+b).allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
                    func center(_ points: [CGPoint]) -> CGPoint {
                        CGPoint(x: points.reduce(CGFloat.zero) { $0 + $1.x } / CGFloat(points.count),
                                y: points.reduce(CGFloat.zero) { $0 + $1.y } / CGFloat(points.count))
                    }
                    let l = center(a), r = center(b)
                    let point = CGPoint(x: (l.x + r.x) * 0.5, y: (l.y + r.y) * 0.5)
                    let span = hypot(l.x - r.x, l.y - r.y)
                    guard (0.12...0.85).contains(span), (0...1).contains(point.x),
                          (0...1).contains(point.y) else { return }
                    let h = a.map(\.y).max()! - a.map(\.y).min()!
                    let w = a.map(\.x).max()! - a.map(\.x).min()!
                    gaps.append(h / max(0.00001, w))
                    samples.append(point)
                    spans.append(span)
                }
            }
            func spread(_ values: [CGFloat]) -> Double {
                guard let lo = values.min(), let hi = values.max() else { return -1 }
                return Double(hi - lo)
            }
            print("Eye repeatability", revision, mode, "usable", samples.count,
                  "spread", spread(samples.map(\.x)), spread(samples.map(\.y)),
                  "span", spread(spans), "aperture", spread(gaps))
        }
    }
}

checkEyeRepeatability()
for name in ["coffee.png", "landscape.jpg", "night.jpg", "standing.jpg", "portrait.png"] {
    autoreleasepool { check(name) }
}
