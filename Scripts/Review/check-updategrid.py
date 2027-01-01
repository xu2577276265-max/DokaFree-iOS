"""Read XCTest summaries and pixel data for the 1.3 to 1.4 transition."""
from pathlib import Path
import json
import math
import re
import subprocess
import sys
from source_identity import same_app

run, primary = sys.argv[1:]
assert run.isdigit() and primary.isdigit()
root = Path("build") / ("run-" + run)
data = root / "updategrid"


def commit(folder, key):
    receipt = (folder / (key + ".ok")).read_text().strip()
    artifacts = json.loads((folder / "artifacts.json").read_bytes())["artifacts"]
    [entry] = [a for a in artifacts if str(a["id"]) == receipt]
    return entry["workflow_run"]["head_sha"]


def trees(sha):
    assert re.fullmatch("[a-f0-9]{40}", sha)
    return subprocess.check_output(["git", "rev-parse", sha] +
                                   [sha + ":" + p for p in ["DokaFree", "Tests", "UITests", "project.yml"]],
                                   text=True).splitlines()


baseline = "079b93fae2da0036714f6a4358ae46aab053e4e8"
app = commit(Path("build") / ("run-" + primary), "iphone")
instrumented = commit(root, "updategrid")
same_app(instrumented, "HEAD", ["UpgradeSettingsTests.swift", "FinalStyleGridTests.swift",
                                "test-upgrade-effects.sh", "check-update.py"])
assert trees(instrumented)[1:] == trees(app)[1:]
assert (data / "source.txt").read_text().splitlines() == trees(baseline) + trees(app) + trees(instrumented)
report = dict(run=run, app=app, previous=baseline, commit=instrumented, passes=[])
end = 0
devices = set()
for n in range(1, 4):
    current = {}
    for phase, version, build, expected in [("legacy", "1.3.0", "5", 1), ("current", "1.4.0", "6", 3)]:
        prefix = f"pass-{n}-{phase}"
        outcome = json.loads((data / (prefix + ".json")).read_bytes())
        assert outcome["result"] == "Passed"
        assert outcome["totalTestCount"] == outcome["passedTests"] == expected
        assert outcome["failedTests"] == outcome["skippedTests"] == outcome["expectedFailures"] == 0
        assert end <= outcome["startTime"] < outcome["finishTime"]
        end = outcome["finishTime"]
        device = outcome["devicesAndConfigurations"][0]["device"]
        assert device["modelName"] == "iPhone 12 Pro Max" and device["platform"] == "iOS Simulator"
        outcome_log = (data / (prefix + ".log")).read_text(encoding="utf8", errors="replace")
        assert outcome_log.count(f"UPGRADE_PREFS {version} build {build} six nondefault settings") == 1
        assert outcome_log.count(f"UPGRADE_SNAPSHOT {version} disk 6 defaults 6") == 1
        check = (data / (prefix + ".txt")).read_text()
        assert check.count(f"UPGRADE_DISK {version} six stored preferences confirmed") == 1
        record = json.loads(check.strip().splitlines()[-1].split(" ", 1)[1])
        assert record["version"] == version and record["build"] == build
        assert re.fullmatch("[a-f0-9]{64}", record["executable"])
        if phase == "legacy":
            [initial] = re.findall(r"^UPGRADE_INITIAL_DISK ([0-6])", outcome_log, re.M)
            [stable] = re.findall(r"^UPGRADE_COMMIT_SECONDS (\S+) stable 4", outcome_log, re.M)
            current.update(firstDiskCount=int(initial),stableAfterSeconds=float(stable))
            old = record
            first_device = device
            current.update(start=outcome["startTime"], model=device["modelName"], os=device["osVersion"])
            if device.get("deviceId"):
                assert device["deviceId"] not in devices
                devices.add(device["deviceId"])
            continue
        assert device.get("deviceId") == first_device.get("deviceId")
        assert device["osVersion"] == first_device["osVersion"]
        assert record["executable"] != old["executable"]
        assert (data / (prefix + "-post.txt")).read_text() == check
        assert "Persistent test file retained." in check
        [grid] = re.findall(r"^EFFECT_GRID 140 ([^\n]+)", outcome_log, re.M)
        step, low, high, pair = map(float, grid.split())
        [gray] = re.findall(r"^EFFECT_EXPORT 36 (\S+)", outcome_log, re.M)
        spread = float(gray)
        assert all(math.isfinite(v) for v in (step, low, high, pair, spread))
        assert step > 0.12 and 1 < low <= high <= 255 and 1 < pair <= 255 and 0 <= spread < 2
        current.update(end=end, old=old, new=record, retainedSettings=6, persistentTestFile=True,
                       combinations=140, exports=36, minStep=step, minimum=low, maximum=high,
                       minStylePair=pair, monoSpread=spread)
    report["passes"].append(current)
(root / "updategrid-report.json").write_text(json.dumps(report, indent=2))
print("All three upgrades, six stored preferences, 140 portrait settings and 36 JPEGs per pass verified.")
