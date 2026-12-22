"""Print one xcodebuild destination. Keep diagnostics off stdout."""
import json
import re
import sys

devices = json.load(sys.stdin)["devices"]
candidates = []
for runtime, entries in devices.items():
    match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)*)", runtime)
    if not match:
        continue
    version = tuple(map(int, match[1].split("-")))
    if version < (18,):
        continue
    for device in entries:
        if not device.get("isAvailable") or not device.get("udid"):
            continue
        if not device.get("deviceTypeIdentifier", "").startswith("com.apple.CoreSimulator.SimDeviceType.iPhone-"):
            continue
        candidates.append((device["state"] == "Booted", version, device["name"], device["udid"]))

if not candidates:
    sys.exit("No available iPhone with iOS 18+. Installed runtime keys: " + ", ".join(devices))
_, version, name, udid = max(candidates)
print(f"Selected {name}, iOS {'.'.join(map(str, version))}", file=sys.stderr)
print(f"platform=iOS Simulator,id={udid}")
