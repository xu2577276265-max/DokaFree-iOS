"""Compare shipped IPA, Xcode bundle and pinned Swift sources. No network needed."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import zipfile

root=Path("build").resolve()
run,commit=sys.argv[1:3]
assert run.isdigit() and re.fullmatch('[0-9a-f]{40}',commit)
folder=root/('run-'+run)
ipa=folder/'iphone/DokaFree-unsigned.ipa'
project=folder/'xcode/DokaFree-Xcode.zip'
with zipfile.ZipFile(project) as z:
    sources={n:z.read(n) for n in z.namelist() if n.startswith('DokaFree/') and n.endswith('.swift')}
    assert sorted(sources)==sorted(n for n in subprocess.check_output(
        ['git','ls-tree','-r','--name-only',commit,'--','DokaFree']).decode().splitlines() if n.endswith('.swift'))
    for name,data in sources.items():
        assert data==subprocess.check_output(['git','show',commit+':'+name])
    combined=b'\n'.join(sources.values()).decode('utf8')
    deps=set(s.split('.')[0] for s in re.findall(r'(?m)^import (\S+)',combined))
    apple={'SwiftUI','Foundation','CoreGraphics','AVFoundation','MetalKit','Metal','Vision','CoreML',
           'CoreMotion','Photos','PhotosUI','CoreImage','ImageIO','UIKit'}
    assert deps<=apple, deps-apple
    assert not re.search(r'(?i)https?://|\b(?:URLSession|URLRequest|NWConnection|NSURLConnection|WKWebView|CKContainer|StoreKit|SecItemCopyMatching|CLLocationManager|PHAsset\.fetchAssets)\b',combined)
    # The camera-permission placeholder and the unsaved-photo notice can
    # open this app's system settings. Neither accepts an external URL.
    settings = 'URL(string: UIApplication.openSettingsURLString)'
    assert combined.count('URL(') == combined.count(settings) + combined.count('openURL(')
    assert combined.count(settings) == combined.count('openURL(url)') == combined.count('openURL(') == 2
    assert 'camera.permissionDenied, let url = ' + settings in combined
    assert 'issue == .permission, let url = ' + settings in combined
    assert 'UIApplication.shared.open' not in combined
    assert 'CIFilter.blendWithAlphaMask()' in combined
    assert 'PHPhotoLibrary.requestAuthorization(for: .addOnly)' in combined and '.readWrite' not in combined
    assert 'PhotosPicker(' in combined and 'loadTransferable(type: Data.self)' in combined
    assert 'VNClassifyImageRequest' in combined and 'VNCalculateImageAestheticsScoresRequest' in combined
    assert 'VNRecognizeTextRequest' in combined and 'VNDetectFaceLandmarksRequest' in combined
    assert 'VNGeneratePersonSegmentationRequest()' in combined
    assert 'VNDetectFaceCaptureQualityRequest()' in combined
    assert 'PortraitTrigger()' in combined and 'PortraitPlanner()' in combined
    assert 'CIColorBlendMode' in combined
    assert 'CIColorCube' in combined and 'PortraitCrop.proposals(' in combined
    assert 'watermark' not in combined.lower()
    assert 'XCRemoteSwiftPackageReference' not in z.read('DokaFree.xcodeproj/project.pbxproj').decode()
with zipfile.ZipFile(ipa) as z:
    prefix='Payload/DokaFree.app/'
    plist=plistlib.loads(z.read(prefix+'Info.plist'))
    assert (plist['CFBundleShortVersionString'], plist['CFBundleVersion']) == ('1.5.0','7')
    assert 'NSAppTransportSecurity' not in plist and 'LSApplicationQueriesSchemes' not in plist
    assert not any('Location' in key or 'Microphone' in key or 'Tracking' in key for key in plist)
    assert not any(n.endswith(('.dylib','.appex','.swift','.tflite','.mobileprovision')) or '.framework/' in n for n in z.namelist())
    exe=z.read(prefix+'DokaFree')
    assert not any(k in exe for k in [b'URLSession', b'http:', b'https:', b'NSURLConnection', b'__xctest', b'DOKA_GUIDE_SAMPLE'])
    ncmds,total=struct.unpack_from('<II',exe,16)
    offset=32
    libs=[]
    for _ in range(ncmds):
        cmd,size=struct.unpack_from('<II',exe,offset)
        assert size>=8 and offset+size<=len(exe)
        if cmd & 0x7fffffff in (0xc,0x18,0x1f,0x23):
            nameoff,=struct.unpack_from('<I',exe,offset+8)
            name=exe[offset+nameoff:offset+size].split(b'\0')[0].decode()
            assert name.startswith(('/System/Library/Frameworks/', '/usr/lib/', '@rpath/libswift')), name
            assert not any(p in name for p in ['StoreKit', 'CloudKit', 'WebKit', '/Network.framework/', 'CFNetwork'])
            libs.append(name)
        if cmd==0x32:
            platform,minOS,sdk=struct.unpack_from('<III',exe,offset+8)
            assert platform==2 and minOS>>16==16
        offset+=size
    assert offset==32+total
    for part in ('Vision','AVFoundation','CoreMotion','Metal','SwiftUI','Photos'):
        assert any('/'+part+'.framework/' in path for path in libs)
def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
out=dict(run=run,commit=commit,ipaSHA256=digest(ipa),xcodeSHA256=digest(project),sdk=plist['DTSDKName'],
         sourceModules=sorted(deps),swiftFiles=len(sources),libraries=sorted(libs),
         declaredUsage=sorted(k for k in plist if k.endswith('UsageDescription')),
         selection='PhotosPicker',writeAccess='addOnly',review='Static app source and binary checks only')
(folder/'offline-report.json').write_text(json.dumps(out,indent=2),encoding='utf8')
print(run,plist['DTSDKName'],len(sources),'Swift files,',len(libs),'system dependencies. Photo selection + add-only access.')
