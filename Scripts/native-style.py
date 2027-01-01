"""Compile the unmodified mask and colour functions of the iOS extension on macOS."""
from pathlib import Path

source = Path('DokaFree/Sources/PortraitRendering.swift').read_text(encoding='utf8')
body = source[source.index('    func personMatte('):source.index('    /// A contact sheet')]
assert 'VNGeneratePersonSegmentationRequest()' in body
assert 'func applyFinish(' in body and 'func blend(' in body
assert 'UIImage' not in body
build = Path('build')
build.mkdir(exist_ok=True)
prefix = '''import Foundation
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

// Only the iOS container is replaced. Compile its original implementations.
final class FilmPipeline {
    let context = CIContext(options: [.cacheIntermediates: false])
'''
(build/'NativeStyle.swift').write_text(prefix+body+'}\n', encoding='utf8')
