"""Verify newly written files on the temporary Actions simulator only."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


def media(device):
    listing = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"]))
    found = [d for devices in listing["devices"].values() for d in devices if d["udid"] == device]
    if len(found) != 1 or found[0]["state"] != "Booted" or found[0]["name"] != "iPhone 12 Pro Max":
        raise SystemExit("Expected the disposable iPhone 12 Pro Max")
    data = Path(found[0]["dataPath"]).resolve()
    if data.name != "data" or data.parent.name != device:
        raise SystemExit("Unexpected device directory")
    return data / "Media" / "DCIM"


def originals(directory):
    return {p for p in directory.glob("*/*") if p.suffix.lower() in {".jpg", ".jpeg", ".heic", ".png"}}


if __name__ == "__main__":
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Only run this check on a disposable GitHub-hosted runner")
    device_id, step, path = sys.argv[1:]
    folder = media(device_id)
    record = Path(path)
    if step in ("snapshot", "unchanged"):
        # Record checksums, never the contents of the disposable media library.
        digests = {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in originals(folder)}
        if not digests:
            raise SystemExit("No test image in disposable simulator")
        if step == "snapshot":
            record.write_text(json.dumps(digests))
        elif digests != json.loads(record.read_text()):
            raise SystemExit("Import, preview or closing the studio modified the library")
        else:
            print("Picker: photo count and file hashes unchanged")
        sys.exit(0)
    if step == "before":
        record.write_text(json.dumps(sorted(str(p.relative_to(folder)) for p in originals(folder))))
        sys.exit(0)
    baseline = {folder / name for name in json.loads(record.read_text())}
    new = originals(folder) - baseline
    if step == "grant":
        for _ in range(10):
            if new:
                break
            time.sleep(1)
            new = originals(folder) - baseline
        if len(new) != 1:
            raise SystemExit(f"Expected one new photo in DCIM, found {len(new)}")
        image = new.pop()
        properties = subprocess.check_output(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(image)],
                                             text=True)
        if re.findall(r"pixel(?:Width|Height): (\d+)", properties) != ["512", "512"] or image.stat().st_size < 1024:
            raise SystemExit("Output is empty or changed the portrait dimensions")
        print("Photos add-only: saved one 512 x 512 portrait")
    elif step == "revoke":
        if new:
            raise SystemExit(f"Denied access unexpectedly wrote {len(new)} files")
        print("Photos denied: no file written")
    else:
        raise SystemExit("Expected grant or revoke")
