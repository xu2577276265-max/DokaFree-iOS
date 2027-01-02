"""Check the disposable iOS Photos test and the identity of the shipped app."""
from pathlib import Path
import json, re, subprocess, sys, hashlib
from PIL import Image

root=Path("build").resolve()
run, app_run=sys.argv[1:3]
assert run.isdigit() and app_run.isdigit()
job=root/('run-'+run)
src=job/'photos'
meta=json.loads((job/'artifacts.json').read_bytes())["artifacts"]
item=next(a for a in meta if str(a["id"])==(job/'photos.ok').read_text().strip())
assert item['workflow_run']['id']==int(run)
commit=item['workflow_run']['head_sha']
assert re.fullmatch('[0-9a-f]{40}',commit)
app_meta=json.loads((root/('run-'+app_run)/'artifacts.json').read_bytes())['artifacts']
app=next(a for a in app_meta if a['name']=='DokaFree-iOS-IPA')['workflow_run']['head_sha']
assert re.fullmatch('[0-9a-f]{40}',app)
hashes=lambda rev:subprocess.check_output(['git','rev-parse',rev,rev+':DokaFree',rev+':UITests',rev+':project.yml'],text=True).splitlines()
identity=hashes(commit)
assert (src/'source.txt').read_text().splitlines()==identity
from source_identity import same_app
same_app(commit,app,['PhotoAccessTests.swift','check-photo-write.py'])
report=dict(app=app,commit=commit,run=run,passes=[])
end=0
for n in range(1,4):
    entries=[]
    for action in ['grant','revoke']:
        prefix=f"{n}-{action}"
        result=json.loads((src/(prefix+'.json')).read_bytes())
        assert result['result']=='Passed'
        device=result['devicesAndConfigurations'][0]['device']
        assert device['modelName']=='iPhone 12 Pro Max' and device['platform']=='iOS Simulator'
        assert result['failedTests']==result['expectedFailures']==result['skippedTests']==0
        tests=['testSaveWithAddOnlyAccess','testRomySettingsSurviveRelaunch'] if action=='grant' else ['testDeniedPhotoAccess']
        assert len(tests)==result['passedTests']==result['totalTestCount']
        assert end<=result['startTime']<result['finishTime']
        end=result['finishTime']
        log=(src/(prefix+'.log')).read_text(encoding='utf8',errors='replace')
        assert re.search(r"^\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*$",log,re.M)
        assert log.count('Selected Doka portrait for Photos')==1
        for test in tests:
            assert log.count(" "+test+"]' passed")==1
        if action=='grant':
            for switch in ['portrait.autoZoom','portrait.voice']:
                for transition in ['1 -> 0','0 -> 1']:
                    assert log.count('Setting '+switch+' '+transition+' frame')==1, (n,switch,transition)
        if action == 'revoke':
            assert len(re.findall('Save notice controls .*reachable true true', log)) == 1
            assert log.count('Denied notice persisted, offered Settings and closed on request') == 1
        message='Photos add-only: saved one 512 x 512 portrait' if action=='grant' else 'Photos denied: no file written'
        assert message==(src/(prefix+'.txt')).read_text().strip()
        pic='19-portrait-save.png' if action=='grant' else '20-portrait-denied.png'
        path=src/prefix/pic
        with Image.open(path) as screenshot:
            assert screenshot.width >= 600 and screenshot.height>=1000
            screenshot.verify()
        entries.append(dict(tests=tests,device=device['modelName'],version=device['osVersion'],
                             start=result['startTime'],end=end,evidence=message,
                             screenshot=str(path.relative_to(src).as_posix()),
                             sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
    assert entries[0]['sha256']!=entries[1]['sha256']
    report['passes'].append(entries)
(job/'photos-report.json').write_text(json.dumps(report,indent=2),encoding='utf8')
print('Photos and relaunch:',len(report['passes']),'rounds for',app)
