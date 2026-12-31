"""Confirm that code and assets bundled by XcodeGen match the pinned commit."""
import sys, subprocess, zipfile, hashlib, re, xml.etree.ElementTree as ET, json, pathlib
p=pathlib.Path(sys.argv[1])
commit=sys.argv[2]
assert re.fullmatch('[a-f0-9]{40}',commit)
source = subprocess.check_output(['git','ls-tree','-r','--name-only',commit,'--','DokaFree','Tests','UITests']).decode().splitlines()
assert source and all('..' not in key for key in source)
with zipfile.ZipFile(p) as archive:
    assert archive.testzip() is None
    names=set(archive.namelist())
    for key in names:
        assert '..' not in pathlib.PurePosixPath(key).parts and not key.startswith('/') and not key.lower().endswith(('.p12','.mobileprovision','.pem','.key','.xcuserstate'))
    for key in source:
        expected=subprocess.check_output(['git','show',commit+':'+key])
        assert archive.read(key)==expected,key
    assert sorted(key for key in names if key.endswith('.swift') and key.startswith(('DokaFree/','Tests/','UITests/')))==sorted(key for key in source if key.endswith('.swift'))
    pbx=archive.read('DokaFree.xcodeproj/project.pbxproj').decode()
    assert 'DEVELOPMENT_TEAM = "";' in pbx
    assert 'IPHONEOS_DEPLOYMENT_TARGET = 16.0;' in pbx
    assert 'SWIFT_VERSION = 5.0;' in pbx
    assert 'XCRemoteSwiftPackageReference' not in pbx
    for key in source:
        if key.startswith('DokaFree/') and key.endswith('.swift'):
            assert pathlib.PurePosixPath(key).name+' in Sources' in pbx, key
    scheme="DokaFree.xcodeproj/xcshareddata/xcschemes/DokaFree.xcscheme"
    if any(k.startswith('UITests/') for k in source):
        root=ET.fromstring(archive.read(scheme))
        tests={k.attrib.get("BlueprintName") for k in root.iter('BuildableReference')}
        assert {'DokaFree','DokaFreeTests','DokaFreeUITests'} <= tests,tests
    print(json.dumps(dict(commit=commit,files=len(source),sha256=hashlib.sha256(p.read_bytes()).hexdigest(),project=p.name)))
