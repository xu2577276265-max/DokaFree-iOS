"""Connect one test video frame to the unmodified Metal renderer in a disposable simulator."""
import os
from pathlib import Path


def prepare(camera, view):
    # Only change the existing simulator sample path. Never report a ready
    # camera, enable capture, or claim the test source came from a physical lens.
    tag = "#if DEBUG && targetEnvironment(simulator)"
    slot = "        sampleFrame = pipeline.renderUIImage(pipeline.apply(to: cropped, params: params, includeGrain: false))"
    replacement = """        if ProcessInfo.processInfo.environment["DOKA_TEST_METAL"] == "1" {
            guard pipeline.device != nil else { fatalError("Simulator Metal unavailable") }
            let options: [String: Any] = [
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var storage: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, bitmap.width, bitmap.height,
                kCVPixelFormatType_32BGRA, options as CFDictionary, &storage)
            guard status == kCVReturnSuccess, let buffer = storage else { fatalError("No BGRA buffer") }
            // Model captureOutput: the producer has already finished writing
            // a valid BGRA buffer. Do not use the GPU under test to prepare
            // its own input. Measure the actual bytes before the hand-off.
            let brightness: Int = {
                guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                    fatalError("Cannot prepare BGRA input")
                }
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                let row = CVPixelBufferGetBytesPerRow(buffer)
                let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                guard let address = CVPixelBufferGetBaseAddress(buffer),
                      let context = CGContext(data: address, width: bitmap.width, height: bitmap.height,
                                              bitsPerComponent: 8, bytesPerRow: row,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else {
                    fatalError("No writable BGRA input")
                }
                context.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
                context.flush()
                let bytes = address.assumingMemoryBound(to: UInt8.self)
                var total = 0, count = 0
                for y in stride(from: 0, to: bitmap.height, by: 8) {
                    for x in stride(from: 0, to: bitmap.width, by: 8) {
                        let i = y * row + x * 4
                        total += Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])
                        count += 3
                    }
                }
                return total / max(1, count)
            }()
            precondition(brightness > 28)
            sampleMeter = "BGRA " + String(brightness) + " " + (pipeline.device?.name ?? "missing")
            let video = pipeline.cropToAspect(CIImage(cvPixelBuffer: buffer), ratio: aspectRatio)
            let output = pipeline.apply(to: video, params: params, includeGrain: false)
            frameLock.lock()
            frame = output
            frameLock.unlock()
            sampleFrame = nil
        } else {
    """ + slot + """
        }"""
    marker = "        if camera.sampleFrame != nil { return true }"
    for source, token in [(camera, slot), (view, marker)]:
        assert source.count(token) == 1
        assert source.rfind(tag, 0, source.index(token)) > source.rfind("#endif", 0, source.index(token))
    property_line = "@Published private(set) var sampleFrame: UIImage?"
    value = ".accessibilityValue(fullLengthStatus(state))"
    assert camera.count(property_line) == view.count(value) == 1
    updated = camera.replace(slot, replacement).replace(property_line, property_line + '\n    private(set) var sampleMeter = "reference"')
    assert updated.split("// MARK: - Metal viewfinder")[1] == camera.split("// MARK: - Metal viewfinder")[1]
    adapted = view.replace(marker, "        if camera.sampleFrame != nil || camera.latestCIImage != nil { return true }")
    adapted = adapted.replace(value, '.accessibilityValue(camera.sampleMeter)')
    return updated, adapted


if __name__ == "__main__":
    assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    assert os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("DOKA_TEST") == "metal"
    manager = Path("DokaFree/Sources/CameraManager.swift")
    screen = Path("DokaFree/Sources/ContentView.swift")
    a, b = prepare(manager.read_text(), screen.read_text())
    manager.write_text(a)
    screen.write_text(b)
