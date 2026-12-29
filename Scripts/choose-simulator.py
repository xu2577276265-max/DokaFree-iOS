"""Pick an available iPhone with the most recent iOS runtime (at least iOS 18)."""
import json
import os
import subprocess
import sys


def preferred_iphone(devices, major=None):
    choices = []
    for runtime, simulators in devices.items():
        if ".iOS-" not in runtime:
            continue
        version = tuple(map(int, runtime.split(".iOS-")[-1].split("-")))
        if version[0] < 18 or (major and str(version[0]) != str(major)):
            continue
        for device in simulators:
            if not device.get("isAvailable") or not device["name"].startswith("iPhone"):
                continue
            name = device["name"]
            regular = not any(term in name for term in ("Max", "Plus", "mini", "SE"))
            choices.append((version, regular, name.endswith(" Pro"), name, device["udid"]))
    if not choices:
        raise SystemExit("No available iOS 18+ iPhone simulator. Install a simulator runtime in Xcode.")
    return max(choices)


if __name__ == "__main__":
    result = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"])
    ios, _, _, model, device_id = preferred_iphone(json.loads(result)["devices"], os.getenv("DOKA_IOS_MAJOR"))
    print(model, "iOS", ".".join(map(str, ios)), file=sys.stderr)
    print(device_id)
