"""Verify an actual in-place install on the throwaway GitHub simulator."""
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys


def simctl(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()


def inspect(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == "com.dokafree.camera"
    assert info["CFBundleExecutable"] == "DokaFree"
    binary = sha256((bundle / "DokaFree").read_bytes())
    # Xcode can move most of a Debug target's code into this library.
    debug = bundle / "DokaFree.debug.dylib"
    if debug.is_file():
        binary.update(debug.read_bytes())
    return dict(version=info["CFBundleShortVersionString"],
                build=info["CFBundleVersion"],
                executable=binary.hexdigest())


def check(device, step, built, path):
    if (os.environ.get("GITHUB_ACTIONS") != "true" or
            os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted" or
            os.environ.get("DOKA_VERIFY_UPDATE") != "1"):
        raise SystemExit("This test requires a disposable hosted simulator")
    work = Path(path).resolve().parent
    assert (work / "udid").read_text().strip() == device
    listing = json.loads(simctl("list", "devices", "-j"))
    found = [d for devices in listing["devices"].values() for d in devices if d["udid"] == device]
    assert len(found) == 1 and found[0]["name"] == "iPhone 12 Pro Max" and found[0]["state"] == "Booted"
    data = Path(found[0]["dataPath"]).resolve()
    assert data.name == "data" and data.parent.name == device
    app_id = "com.dokafree.camera"
    installed = Path(simctl("get_app_container", device, app_id, "app")).resolve()
    docs = (Path(simctl("get_app_container", device, app_id, "data")) / "Documents").resolve()
    assert data in installed.parents and data in docs.parents and docs.is_dir()
    current = inspect(installed)
    assert current == inspect(Path(built))
    if os.environ.get("DOKA_VERIFY_SAVED_PREFERENCES") == "1":
        prefs = (docs.parent / "Library/Preferences" / (app_id + ".plist")).resolve()
        assert docs.parent in prefs.parents and prefs.is_file()
        stored = plistlib.loads(prefs.read_bytes())
        expected = {"doka_portrait_framing": "全身", "doka_auto_zoom": False,
                    "doka_voice": True, "doka_haptics": False, "doka_grid": False,
                    "doka_auto_retouch": False}
        wrong = [k for k, v in expected.items() if k not in stored or stored[k] != v]
        assert not wrong, (step, current["version"], wrong)
        print("UPGRADE_DISK", current["version"], "six stored preferences confirmed")
    # A test marker models a persistent file. The real in-memory editor is
    # deliberately transient and is never used as proof of data migration.
    marker = docs / "doka-update-check.txt"
    if step == "before":
        assert not marker.exists()
        with marker.open("x") as file:
            file.write("Doka Free simulator update check")
        Path(path).write_text(json.dumps(current))
    elif step == "after":
        old = json.loads(Path(path).read_text())
        assert old["executable"] != current["executable"]
        assert marker.read_text() == "Doka Free simulator update check"
        print("Original app replaced. Persistent test file retained.")
    else:
        raise SystemExit("Expected before or after")
    print(step, json.dumps(current, sort_keys=True))


if __name__ == "__main__":
    check(*sys.argv[1:])
