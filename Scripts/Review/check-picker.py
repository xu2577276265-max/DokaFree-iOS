"""Ensure the picker really read the photo and the grade changed the studio preview."""
from pathlib import Path
import hashlib, json, re, subprocess, sys
from PIL import Image
import numpy as np

base=Path("build").resolve()
run,main=sys.argv[1:3]
assert run.isdigit() and main.isdigit()
def receipt(number,folder):
    root=base/('run-'+number)
    ident=(root/(folder+'.ok')).read_text().strip()
    found=next(a for a in json.loads((root/'artifacts.json').read_bytes())['artifacts'] if str(a['id'])==ident)
    assert found['workflow_run']['id']==int(number)
    commit=found['workflow_run']['head_sha']
    assert re.fullmatch('[a-f0-9]{40}',commit)
    return commit
def tree(rev):
    return subprocess.check_output(['git','rev-parse',rev,*[rev+':'+p for p in
        ['DokaFree','Tests','UITests','project.yml']]],text=True).splitlines()
commit=receipt(run,'picker')
app=receipt(main,'iphone')
from source_identity import same_app
same_app(commit, 'HEAD', ['SystemPickerTests.swift'])
root=base/('run-'+run)
folder=root/'picker'
assert (folder/'source.txt').read_text().splitlines()==tree(commit)
assert tree(commit)[1:]==tree(app)[1:]==tree('HEAD')[1:]
test=subprocess.check_output(['git','show',commit+':Scripts/SystemPickerTests.swift']).decode('utf8')
assert 'DOKA_UI_TEST_PHOTO' not in test and 'app.launchEnvironment' not in test
report=dict(app=app,commit=commit,run=run,passes=[])
previous=0
for n in range(1,4):
    prefix=f'pass-{n}'
    result=json.loads((folder/(prefix+'.json')).read_bytes())
    assert result['result']=='Passed'
    assert result['passedTests']==result['totalTestCount']==1
    assert result['failedTests']==result['expectedFailures']==result['skippedTests']==0
    assert previous<=result['startTime']<result['finishTime']
    previous=result['finishTime']
    device=result['devicesAndConfigurations'][0]['device']
    assert device['modelName']=='iPhone 12 Pro Max' and device['platform']=='iOS Simulator'
    assert device['osVersion'].startswith(('26.','27.'))
    log=(folder/(prefix+'.log')).read_text(encoding='utf8',errors='replace')
    assert log.count(" testOpenSystemPickerAndPreviewPortrait]' passed")==1
    assert log.count('Picker passed: system photo, portrait, original, two recommendations, grade, close')==1
    assert log.count('Picker confirmed the same image on two screenshots')==1
    seconds=re.findall(r'^Studio original matched after selection (\S+)',log,re.M)
    assert len(seconds)==1 and float(seconds[0])>=0
    matches=re.findall(r'^Studio print mean difference (\S+)',log,re.M)
    assert matches and float(matches[-1])<23
    assert (folder/(prefix+'.txt')).read_text().strip()=='Picker: photo count and file hashes unchanged'
    proof={}
    thumbnails=[]
    for key in ['22-picker','23-picker-portrait','24-picker-grade']:
        png=folder/prefix/(key+'.png')
        proof[key]=hashlib.sha256(png.read_bytes()).hexdigest()
        with Image.open(png) as img:
            assert img.format=='PNG' and img.size==(1284,2778)
            w,h=img.size
            arr=np.array(img.convert('RGB'),dtype=np.int16)
            thumbnails.append(arr[int(h*.21):int(h*.41),int(w*.27):int(w*.73)].copy())
    assert len(set(proof.values()))==3
    delta=np.abs(thumbnails[1]-thumbnails[2])
    assert float(delta.mean())>1 and float((delta.max(axis=2)>2).mean())>.2
    report['passes'].append(dict(model=device['modelName'],os=device['osVersion'],
        start=result['startTime'],end=previous,screens=proof,photoHashesUnchanged=True,
        difference=round(float(delta.mean()),4),studioMatch=round(float(matches[-1]),3),
        simulatorWait=round(float(seconds[0]),3)))
(root/'picker-report.json').write_text(json.dumps(report,indent=2),encoding='utf8')
print('System Photos picker, original library files and regrade verified',
      [row['difference'] for row in report['passes']])
