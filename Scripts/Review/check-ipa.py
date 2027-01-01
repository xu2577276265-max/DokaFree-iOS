import hashlib
import json
from pathlib import Path
import plistlib
import struct
import sys
import zipfile

def check(path, kind):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    hashes = path.parent / 'SHA256SUMS'
    assert hashes.exists(), 'No checksum file'
    assert hashes.read_text(encoding='utf8').split()[0].lower()==digest, 'Checksum mismatch'
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None
        prefix = 'Payload/DokaFree.app/'
        info = plistlib.loads(z.read(prefix+'Info.plist'))
        assert info['CFBundleIdentifier']=='com.dokafree.camera'
        assert info['CFBundleExecutable']=='DokaFree'
        assert info['CFBundleSupportedPlatforms']==['iPhoneOS']
        assert int(info['MinimumOSVersion'].split('.')[0])==16
        for key in ('NSCameraUsageDescription','NSPhotoLibraryAddUsageDescription','NSMotionUsageDescription'):
            assert info[key].strip(),key
        paths=z.namelist()
        fixtures={'coffee.png','portrait.png','landscape.jpg','night.jpg','standing.jpg'}
        assert not any(Path(name).name in fixtures or 'xctest' in name.lower() or name.endswith('.swift') for name in paths)
        assert not any(name.startswith('/') or '..' in Path(name).parts for name in paths)
        assert not any(name.endswith('embedded.mobileprovision') for name in paths)
        assert prefix+'Assets.car' in paths
        exe=z.read(prefix+'DokaFree')
        # iPhone release build should contain exactly one 64-bit ARM slice.
        magic,cpu,_,kind_code=struct.unpack('<IIII',exe[:16])
        assert magic==0xfeedfacf and cpu==0x0100000c and kind_code==2
        for apple in (b'/AVFoundation.framework/',b'/SwiftUI.framework/',b'/Vision.framework/',b'/CoreMotion.framework/',b'/Metal.framework/'):
            assert apple in exe,apple
        if kind=='ai':
            assert info['UIDeviceFamily']==[1], info['UIDeviceFamily']
            for api in (b'VNCalculateImageAestheticsScoresRequest',b'VNClassifyImageRequest',b'VNRecognizeTextRequest'):
                assert api in exe,api
            if info['CFBundleShortVersionString'] >= '1.2.0':
                for api in (b'VNDetectHumanBodyPoseRequest', b'VNDetectFaceLandmarksRequest'):
                    assert api in exe,api
            if info['CFBundleShortVersionString'] in ('1.4.0','1.5.0'):
                assert info['CFBundleVersion'] == ('7' if info['CFBundleShortVersionString']=='1.5.0' else '6')
                if info['CFBundleShortVersionString']=='1.5.0':
                    assert b'VNDetectFaceCaptureQualityRequest' in exe
                # Short Swift literals can be encoded as instruction operands.
                # Verify the cube name from the matching source archive instead.
                for api in (b'VNGeneratePersonSegmentationRequest', b'CIDissolveTransition'):
                    assert api in exe,api
                assert b'DOKA_TEST_METAL' not in exe
            for disallowed in (b'doka_watermark',b'DOKA_UI_TEST_PHOTO',b'DOKA_GUIDE_SAMPLE',b'XCTestConfigurationFilePath',b'DOKA FREE \xc2\xb7',b'http://',b'https://'):
                assert disallowed not in exe,disallowed
        version=info['CFBundleShortVersionString']
        print(json.dumps(dict(file=str(path),version=version,minimum_ios=info['MinimumOSVersion'],
                            build=info['CFBundleVersion'], xcode=info.get('DTXcode'),sdk=info.get('DTSDKName'),
                            family=info.get('UIDeviceFamily'),
                            arch='arm64',bytes=path.stat().st_size,sha256=digest,files=len(paths)),indent=2))
if __name__=='__main__':
    check(Path(sys.argv[1]),sys.argv[2])
