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

for name in ["coffee.png", "landscape.jpg", "night.jpg", "standing.jpg", "portrait.png"] {
    autoreleasepool { check(name) }
}
