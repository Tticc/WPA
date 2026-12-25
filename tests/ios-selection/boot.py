"""Select an installed iOS 27 runtime and verify that it actually boots on CI."""
import json
import os
from pathlib import Path
import subprocess


def simctl(*args, timeout=240):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout).strip()


out = Path("evidence")
out.mkdir(exist_ok=True)
inventory = json.loads(simctl("list", "-j"))
(out / "inventory.json").write_text(json.dumps(inventory, indent=2))
runtimes = [r for r in inventory["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS 27.")]
if not runtimes:
    raise SystemExit("::error::No available iOS 27 runtime. Installed: " +
                     ", ".join(r["name"] for r in inventory["runtimes"]))

preferred_names = ("iPhone 18 Pro Max", "iPhone 18 Pro", "iPhone 17 Pro Max", "iPhone 17 Pro")


def runtime_key(r):
    return (tuple(map(int, r["version"].split("."))), "iPhone19-4" not in r["identifier"])


def pick_phone(phones):
    return next((d for target in preferred_names for d in phones if d["name"] == target), phones[0])


# Prefer any iOS 27 runtime that already has a single-display (non-Duo) iPhone.
candidates = []
for r in runtimes:
    rid = r["identifier"]
    phones = [d for d in inventory["devices"].get(rid, []) if d["isAvailable"] and d["name"].startswith("iPhone")]
    single = [d for d in phones if "Duo" not in d["name"]]
    if single:
        candidates.append((r, pick_phone(single)))

if candidates:
    runtime, phone = max(candidates, key=lambda item: runtime_key(item[0]))
    rid = runtime["identifier"]
    udid, name = phone["udid"], phone["name"]
else:
    # Try creating a non-Duo iPhone on a compatible iOS 27 runtime.
    compatible = [
        r for r in sorted(runtimes, key=runtime_key, reverse=True)
        if any(
            t.get("name", "").startswith("iPhone") and "Duo" not in t.get("name", "")
            for t in r.get("supportedDeviceTypes", [])
        )
    ]
    if compatible:
        runtime = compatible[0]
        rid = runtime["identifier"]
        types = [
            t for t in runtime.get("supportedDeviceTypes", [])
            if t.get("name", "").startswith("iPhone") and "Duo" not in t.get("name", "")
        ]
        dtype = next((t for target in preferred_names for t in types if t.get("name") == target), types[0])
        name = dtype["name"]
        udid = simctl("create", name, dtype["identifier"], rid)
    else:
        # Last resort: use the highest available iOS 27 runtime's Duo device.
        runtime = max(runtimes, key=runtime_key)
        rid = runtime["identifier"]
        phones = [d for d in inventory["devices"].get(rid, []) if d["isAvailable"] and d["name"].startswith("iPhone")]
        if not phones:
            raise SystemExit(f"::error::No available iPhone simulator on {runtime['name']} ({rid})")
        phone = phones[0]
        udid, name = phone["udid"], phone["name"]

print(f"::notice::Selected {name} on {runtime['name']} ({rid})")
print(simctl("bootstatus", udid, "-b", timeout=480))
shot_args = ["io", udid, "screenshot"]
if "Duo" in name:
    shot_args.append("--display=1")
shot_args.append(str(out / "boot.png"))
simctl(*shot_args)
description = f"{name} running {runtime['name']} ({runtime['buildversion']})"
print(f"::notice::{description} booted and captured")
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    print(description, file=summary)
with open(os.environ["GITHUB_ENV"], "a") as env:
    print(f"SIMULATOR_ID={udid}", file=env)
