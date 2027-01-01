"""Reopen saved 12 MP test outputs independently of ImageIO and UIKit."""
from pathlib import Path
from PIL import Image
import numpy as np
import re, sys, hashlib, json, subprocess

root=Path("build").resolve()
run,main=sys.argv[1:3]
assert run.isdigit() and main.isdigit()
def artifact(which,name):
    folder=root/('run-'+which)
    receipt=(folder/(name+'.ok')).read_text().strip()
    obj=next(r for r in json.loads((folder/'artifacts.json').read_bytes())['artifacts'] if str(r['id'])==receipt)
    assert obj['workflow_run']['id']==int(which)
    return obj
job=root/('run-'+run)
src=job/'fullsize'
obj=artifact(run,'fullsize')
assert obj['name']=='DokaFree-fullsize'
commit=obj['workflow_run']['head_sha']
app=artifact(main,'iphone')['workflow_run']['head_sha']
def tree(rev):
    return subprocess.check_output(['git','rev-parse',rev,*[rev+':'+file for file in
        ['DokaFree','Tests','UITests','project.yml']]],text=True).splitlines()
assert re.fullmatch('[a-f0-9]{40}',commit) and re.fullmatch('[a-f0-9]{40}',app)
assert tree(commit)==(src/'source.txt').read_text().splitlines()
from source_identity import same_app
same_app(commit,app)
same_app(commit,'HEAD',['FullSizeTests.swift','test-portrait-sequence.sh'])
report=dict(commit=commit,app=app,run=run,passes=[])
end=0
for n in range(1,4):
    stem='pass-'+str(n)
    data=json.loads((src/(stem+'.json')).read_bytes())
    device=data['devicesAndConfigurations'][0]['device']
    assert device['modelName']=='iPhone 12 Pro Max' and device['platform']=='iOS Simulator'
    assert data['result']=='Passed' and data['totalTestCount']==data['passedTests']==1
    assert data['skippedTests']==data['expectedFailures']==data['failedTests']==0
    assert end<=data['startTime']<data['finishTime']
    end=data['finishTime']
    log=(src/(stem+'.log')).read_text(encoding='utf8',errors='replace')
    assert re.search(r'^\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*$',log,re.M)
    assert log.count(" testFullSizeOrientationRetouchAndReopen]' passed")==1
    photos={}
    grids=[]
    for key,mirrored in [('full-upright','false'),('full-mirrored','true')]:
        file=src/stem/(key+'.jpg')
        match=re.search('Full size 3024x4032 mirrored '+mirrored+
            r' orientation error (\S+) opposite (\S+) film change (\S+) bytes (\d+)',log)
        assert match,key
        error,opposite,change=[float(s) for s in match.groups()[:3]]
        assert 0<=error<4 and opposite>error+12 and change>1
        assert file.stat().st_size==int(match[4])
        with Image.open(file) as image:
            assert image.format=='JPEG' and image.size==(3024,4032) and image.getexif().get(274,1)==1
            assert image.getexif().get(34853) is None
            image.load()
            grids.append(np.array(image.convert('RGB'),dtype=np.uint8)[::16,::16,:].astype(np.int16))
        photos[key]=dict(sha256=hashlib.sha256(file.read_bytes()).hexdigest(),width=3024,height=4032,
                         bytes=file.stat().st_size,inputOrientationError=error,filmDelta=change)
    normal=float(np.abs(grids[0]-grids[1]).mean())
    flipped=float(np.abs(grids[0]-grids[1][:,::-1]).mean())
    assert flipped<normal*0.5,(flipped,normal)
    styles={}
    for key,diff,opposite,length in re.findall(r'^Full style (\S+) 3024x4032 (\S+) (\S+) (\d+)', log, re.M):
        assert key not in styles and 1<float(diff)<float(opposite)-12 and int(length)>0
        styles[key]=dict(filmDelta=float(diff),oppositeDelta=float(opposite),bytes=int(length))
    assert set(styles)=={'flash','cinema'}
    report['passes'].append(dict(model=device['modelName'],os=device['osVersion'],start=data['startTime'],
        end=end,images=photos,mirrorDelta=round(flipped,2),oppositeDelta=round(normal,2),styles=styles))
(job/'fullsize-report.json').write_text(json.dumps(report,indent=2),encoding='utf8')
print('Verified all six 3024x4032 JPEGs, geometry, grade, orientation and mirrors',
      [(p['mirrorDelta'],p['oppositeDelta']) for p in report['passes']])
