"""Verify the extra portrait exercise links to the same app and renders its lock."""
from pathlib import Path
from PIL import Image
import numpy as np
import json, re, subprocess, sys, hashlib

base=Path("build").resolve()
run, main=sys.argv[1:3]
assert run.isdigit() and main.isdigit()
def records(which):
    return json.loads((base/('run-'+which)/'artifacts.json').read_bytes())['artifacts']
job=base/('run-'+run)
src=job/'sequence'
item=next(a for a in records(run) if str(a['id'])==(job/'sequence.ok').read_text().strip())
assert item['workflow_run']['id']==int(run) and item['name']=='DokaFree-sequence'
commit=item['workflow_run']['head_sha']
app=next(a for a in records(main) if a['name']=='DokaFree-iOS-IPA')['workflow_run']['head_sha']
assert all(re.fullmatch('[a-f0-9]{40}',x) for x in [commit,app])
def hashes(rev):
    return subprocess.check_output(['git','rev-parse',rev,*[rev+':'+name for name in
        ['DokaFree','Tests','UITests','project.yml']]],text=True).splitlines()
assert (src/'source.txt').read_text().splitlines()==hashes(commit)
from source_identity import same_app
same_app(commit,app,['PortraitSequenceTests.swift','test-portrait-sequence.sh'])
evidence=dict(commit=commit,run=run,app=app,passes=[])
end=0
for n in range(1,4):
    stem='pass-'+str(n)
    summary=json.loads((src/(stem+'.json')).read_bytes())
    device=summary['devicesAndConfigurations'][0]['device']
    assert device['platform']=='iOS Simulator' and device['modelName']=='iPhone 12 Pro Max'
    assert summary['result']=='Passed' and summary['passedTests']==summary['totalTestCount']==2
    assert summary['failedTests']==summary['skippedTests']==summary['expectedFailures']==0
    assert end<=summary['startTime']<summary['finishTime']
    end=summary['finishTime']
    log=(src/(stem+'.log')).read_text(encoding='utf8',errors='replace')
    assert re.search(r'^\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*$',log,re.M)
    assert log.count(" testReframeLockPrintAndLoseSubject]' passed")==1
    assert log.count(" testFramingReturnOnSameInput]' passed")==1
    frames=re.findall(r'Framing sample (半身|特写|全身) ([123]) faces 1 tracks (true|false)',log)
    assert [row[:2] for row in frames]==[(mode,str(i)) for mode in ('半身','特写','全身','半身') for i in range(1,4)]
    assert frames[2][2]==frames[-1][2]
    [return_reading]=re.findall(r'Revisit half frame (true|false) (true|false) (\d+) (\d+) ([^\n]+)', log)
    assert return_reading[0]==return_reading[1]==frames[-1][2]
    assert abs(int(return_reading[2])-int(return_reading[3]))<=2
    assert '脚' not in return_reading[4]
    assert log.count('Romy sequence passed: zoom, reframe, green, voice cue, print, release')==1
    faces=re.findall(r'Romy frame (\d+) ',log)
    [aligned] = re.findall(r'Romy confirmed position samples ([3-7])', log)
    assert faces==['1']*(10+int(aligned))+['0'],faces
    assert log.count("Romy check eyes ") == len(faces)
    [open_eyes] = re.findall(r'Romy director passed: obstruction, cleared, simulated blink, countdown restart, fire once observedEyesOpen (true|false)',log)
    zoom=float(re.search('Romy zoom ([0-9.]+) pan',log)[1])
    assert zoom in (1.5,2.0,2.5)
    shot=src/stem/'21-romy-sequence.png'
    with Image.open(shot) as img:
        assert img.size==(1392,1992) and img.format=='PNG'
        pixels=np.array(img.convert('RGB'),dtype=np.int16)
    locked=pixels[1036:1916,24:684,:]
    printed=pixels[1036:1916,708:1368,:]
    def green_count(arr):
        region=arr[160:360,180:480]
        return int((np.max(np.abs(region-np.array([52,211,153])),axis=2)<27).sum())
    green,clean=green_count(locked),green_count(printed)
    assert green > clean+300, (green,clean)
    assert float(np.abs(locked-printed).mean())>1.0
    director=src/stem/'41-portrait-director.png'
    with Image.open(director) as img:
        assert img.size==(1392,1992) and img.format=='PNG'
        guide=np.array(img.convert('RGB'),dtype=np.int16)
    blocked=green_count(guide[78:958,24:684,:])
    cleared=green_count(guide[78:958,708:1368,:])
    assert cleared>blocked+300,(blocked,cleared)
    evidence['passes'].append(dict(device=device['modelName'],os=device['osVersion'],
        returnFrames=len(frames),returnWithEyes=frames[-1][2]=='true',
        returnScores=[int(s) for s in return_reading[2:4]],returnCue=return_reading[4].strip(),
        obstacleGreen=blocked, clearedGreen=cleared, observedEyesOpen=open_eyes=="true", alignedFrames=int(aligned),
        simulatedTriggers=1, directorSHA=hashlib.sha256(director.read_bytes()).hexdigest(),
        start=summary['startTime'],end=end,frames=len(faces),zoom=zoom,greenPixels=green,
        printGreenPixels=clean,sha256=hashlib.sha256(shot.read_bytes()).hexdigest()))
(job/'sequence-report.json').write_text(json.dumps(evidence,indent=2),encoding='utf8')
print('Verified three portrait sequences and green rings',[(x['zoom'],x['greenPixels']) for x in evidence['passes']])
