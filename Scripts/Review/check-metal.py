"""Compare the presentation on screen, independent of the renderer's own metrics."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

import numpy as np
from PIL import Image
from source_identity import same_app

run, primary = sys.argv[1:]
assert run.isdecimal() and primary.isdecimal()
folder = Path("build") / ("run-" + run)
src = folder / "metal"


def commit(number, key):
    path = Path("build") / ("run-" + number)
    ident = int((path / (key + ".ok")).read_text())
    [item] = [a for a in json.loads((path / "artifacts.json").read_bytes())["artifacts"] if a["id"] == ident]
    assert item["workflow_run"]["id"] == int(number)
    return item["workflow_run"]["head_sha"]


sha = commit(run, "metal")
app = commit(primary, "iphone")
same_app(sha, app)
same_app(sha, "HEAD", ["metal-input.py", "MetalViewfinderTests.swift"])
trees = ["DokaFree", "Tests", "UITests", "project.yml"]
assert (src / "source.txt").read_text().splitlines() == subprocess.check_output(
    ["git", "rev-parse", sha, *[sha + ":" + p for p in trees]], text=True).splitlines()
report = dict(run=run, commit=sha, app=app, passes=[])
end = 0
for index in (1, 2, 3):
    name = "pass-" + str(index)
    outcome = json.loads((src / (name + ".json")).read_bytes())
    device = outcome["devicesAndConfigurations"][0]["device"]
    assert device["modelName"] == "iPhone 12 Pro Max" and device["platform"] == "iOS Simulator"
    assert outcome["result"] == "Passed" and outcome["passedTests"] == outcome["totalTestCount"] == 1
    assert outcome["failedTests"] == outcome["skippedTests"] == outcome["expectedFailures"] == 0
    assert end <= outcome["startTime"] < outcome["finishTime"]
    end = outcome["finishTime"]
    log = (src / (name + ".log")).read_text(encoding="utf8", errors="replace")
    assert log.count(" testMetalOrientationAndMirroring]' passed") == 1
    assert re.search(r"^Metal comparison ", log, re.M)
    assert log.count("Viewfinder source ") == 4
    for key in ["26-metal-forward", "28-metal-mirror"]:
        values = re.findall(r"^Viewfinder source " + key + r" BGRA (\d+) ", log, re.M)
        assert len(values) == 1 and int(values[0]) > 28, (key, values)
    photos = []
    hashes = {}
    for key in ["25-still-forward", "26-metal-forward", "27-still-mirror", "28-metal-mirror"]:
        photo = src / name / (key + ".png")
        hashes[key] = hashlib.sha256(photo.read_bytes()).hexdigest()
        with Image.open(photo) as image:
            assert image.size == (1284, 2778) and image.format == "PNG"
            photos.append(np.asarray(image.convert("RGB"), dtype=np.int16)[650:1670:3, 195:1089:3].copy())
    ref, actual, mirrored, actual_mirror = photos
    def error(a, b):
        return round(float(np.abs(a - b).mean()), 4)
    normal = error(actual, ref)
    mirror = error(actual_mirror, mirrored)
    opposite = min(error(actual, mirrored), error(actual_mirror, ref))
    inverted = min(error(actual, ref[::-1]), error(actual_mirror, mirrored[::-1]))
    assert max(normal, mirror) < 8
    assert min(opposite, inverted) > max(normal, mirror) + 16
    report["passes"].append(dict(model=device["modelName"], os=device["osVersion"],
                                 start=outcome["startTime"], end=end, screens=hashes,
                                 normal=normal, mirror=mirror, opposite=opposite, inverted=inverted))
(folder / "metal-report.json").write_text(json.dumps(report, indent=2))
print("Three matched Metal, reference and mirror presentations.")
