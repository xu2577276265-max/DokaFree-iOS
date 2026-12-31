"""Pick an available iPhone with the most recent iOS runtime (at least iOS 18)."""
import json
import os
import subprocess
import sys


def preferred_iphone(devices, major=None, model=None):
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
            if model and name != model:
                continue
            regular = not any(term in name for term in ("Max", "Plus", "mini", "SE"))
            choices.append((version, regular, name.endswith(" Pro"), name, device["udid"]))
    if not choices:
        raise SystemExit("No available iOS 18+ iPhone simulator. Install a simulator runtime in Xcode.")
    return max(choices)


def matching_device(model, major=None):
    """Opt-in for testing a particular screen size on a temporary CI host."""
    runtimes = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "runtimes", "available", "-j"]
    ))["runtimes"]
    # Older simctl versions omit supportedDeviceTypes on runtimes.
    fallback = None
    choices = []
    for runtime in runtimes:
        if not runtime.get("isAvailable") or ".iOS-" not in runtime["identifier"]:
            continue
        version = tuple(map(int, runtime["version"].split(".")))
        if version[0] < 18 or (major and str(version[0]) != str(major)):
            continue
        kinds = runtime.get("supportedDeviceTypes")
        if not kinds:
            if fallback is None:
                fallback = json.loads(subprocess.check_output(
                    ["xcrun", "simctl", "list", "devicetypes", "-j"]
                ))["devicetypes"]
            kinds = fallback
        for kind in kinds:
            if kind.get("name") == model:
                choices.append((version, runtime["identifier"], kind["identifier"]))
    if not choices:
        raise SystemExit(f"Requested simulator unavailable: {model}")
    version, runtime, kind = max(choices)
    udid = subprocess.check_output(["xcrun", "simctl", "create", model, kind, runtime],
                                   text=True).strip()
    print(model, "iOS", ".".join(map(str, version)), file=sys.stderr)
    return udid


if __name__ == "__main__":
    major = os.getenv("DOKA_IOS_MAJOR")
    target = os.getenv("DOKA_SIMULATOR_MODEL")
    if target and os.getenv("GITHUB_ACTIONS") == "true":
        print(matching_device(target, major))
        sys.exit(0)
    result = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"])
    ios, _, _, model, device_id = preferred_iphone(json.loads(result)["devices"], major, target)
    print(model, "iOS", ".".join(map(str, ios)), file=sys.stderr)
    print(device_id)
