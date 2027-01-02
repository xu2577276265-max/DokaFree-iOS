"""Verify the native macOS reports match the production and UI-test sources."""
from pathlib import Path
import json
import re
import subprocess
import sys

base = Path("build").resolve()
run, commit = sys.argv[1:3]
assert run.isdigit() and re.fullmatch('[0-9a-f]{40}', commit)
job = base / ("run-" + run)
src = job / "native"
meta = json.loads((job / "artifacts.json").read_bytes())["artifacts"]
item = next(a for a in meta if str(a["id"]) == (job / "native.ok").read_text().strip())
assert item["workflow_run"]["id"] == int(run)
assert item["workflow_run"]["head_sha"] == commit
source = subprocess.check_output(["git", "rev-parse", commit, commit + ":DokaFree",
    commit + ":UITests"], text=True).splitlines()
assert (src / "source.txt").read_text().splitlines() == source
from source_identity import same_app
same_app(commit,'HEAD',['VisionAcceptance.swift','test-native-vision.sh','native-style.py'])
expected = {
    "portrait.png": ("人像", "doka_portrait,kodak_portra"),
    "coffee.png": ("美食", "kodak_gold,kodak_portra"),
    "landscape.jpg": ("风景", "fuji_chrome,agfa_vista"),
    "night.jpg": ("夜景", "cinestill_800t,ilford_hp5"),
}
record = []
shutter = []
separation = []
for n in range(1,4):
    contents = (src / ("pass-%d.txt" % n)).read_text(encoding="utf8")
    assert contents.strip().endswith("Native Vision acceptance passed")
    assert "estimate(" not in contents and "::error::" not in contents
    assert contents.count("Full body standing.jpg faces 1 ankles true") == 2
    assert contents.count("Full body portrait.png faces 1 ankles false") == 2
    assert contents.count("Eye landmarks confirmed portrait.png") == 2
    assert contents.count("Moment check ") == 2
    assert sorted(re.findall(r"Rechecked eyes on current portrait (true|false)",contents)) == ["false","true"]
    [(open_count, triggered)] = re.findall(r"Shutter sequence measured (\d+) of 20 open, decisions (\d+)", contents)
    assert 9 <= int(open_count) <= 20 and int(triggered)==1 and contents.count("Native shutter ")==20
    shutter.append(dict(frames=20,openEyes=int(open_count),triggers=int(triggered),
                        recovery=['original','viewfinder']))
    for crop in ("true", "false"):
        [quality] = re.findall(r"Moment check " + crop + r" eyes open quality ([0-9.]+) direction ", contents)
        assert 0 < float(quality) <= 1
    assert contents.count("Portrait preview ") == 2
    masks = {}
    for line in contents.splitlines():
        if not line.startswith('Subject separation '):
            continue
        _,_,photo,face,fg,bg,rise,drop = line.split()
        assert photo in {'standing.jpg','portrait.png'} and photo not in masks
        assert 0.6 < float(face) <= 1 and 100 < min(int(fg),int(bg))
        assert int(fg)+int(bg) <= 128*128
        assert 1 < float(rise) <= 255 and -255 <= float(drop) < -1
        masks[photo] = dict(faceMask=float(face),foregroundSamples=int(fg),backgroundSamples=int(bg),
                            foregroundChange=float(rise),backgroundChange=float(drop))
    assert len(masks)==2
    separation.append(masks)
    assert "OCR DOKA2026胶片相机" in contents
    photos={}
    compressed={}
    feature_widths={}
    for line in contents.splitlines():
        if line.startswith("JPEG model "):
            name,scene,score = re.fullmatch(r"JPEG model (\S+) (\S+) score\((\d+)\)",line).groups()
            assert scene == expected[name][0] and 0 <= int(score) <= 100 and name not in compressed
            compressed[name] = int(score)
        if line.startswith("Feature estimate "):
            name,width,scene = re.fullmatch(r"Feature estimate (\S+) (\d+) (\S+)",line).groups()
            assert scene == expected[name][0] and name != 'portrait.png'
            feature_widths.setdefault(name,[]).append(int(width))
        if not line.startswith("Vision "): continue
        match = re.fullmatch(r"Vision (\S+) (\S+) score\((\d+)\) (.+) (\S+)",line)
        name,scene,score,tags,films=match.groups()
        assert expected[name] == (scene,films)
        assert 0 <= int(score) <= 100 and len(tags.split(",")) in range(1,7)
        assert name not in photos
        photos[name]=dict(scene=scene,score=int(score),tags=tags,films=films)
    assert set(photos)==set(expected)
    assert set(compressed)==set(expected)
    assert set(feature_widths)==set(expected)-{'portrait.png'}
    for key in photos:
        photos[key]['jpegScore'] = compressed[key]
        if key in feature_widths:
            sizes = feature_widths[key]
            assert len(sizes)==2 and 0 < sizes[1] <= 480 and sizes[0] > sizes[1]
            photos[key]['independentFeatureWidths'] = sizes
    assert len(set(p["score"] for p in photos.values())) >= 3
    assert len(set(p["tags"] for p in photos.values())) == 4
    record.append(photos)
data={"commit":commit,"run":run,"passes":record,"separation":separation,"shutter":shutter}
(job/"native-report.json").write_text(json.dumps(data,ensure_ascii=False,indent=2),encoding="utf8")
print("Native Vision",run,commit,"verified rounds",len(record))
