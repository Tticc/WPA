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
runtime = max(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))))
rid = runtime["identifier"]
phones = [d for d in inventory["devices"].get(rid, []) if d["isAvailable"] and d["name"].startswith("iPhone")]
single_display = [d for d in phones if "Duo" not in d["name"]]
if single_display:
    preferred_names = ("iPhone 18 Pro Max", "iPhone 18 Pro", "iPhone 17 Pro Max", "iPhone 17 Pro")
    phone = next((d for target in preferred_names for d in single_display if d["name"] == target), single_display[0])
    udid = phone["udid"]
    name = phone["name"]
else:
    name = "iPhone 17 Pro Max"
    udid = simctl("create", name, "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", rid)
print(simctl("bootstatus", udid, "-b", timeout=480))
simctl("io", udid, "screenshot", str(out / "boot.png"))
description = f"{name} running {runtime['name']} ({runtime['buildversion']})"
print(f"::notice::{description} booted and captured")
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    print(description, file=summary)
with open(os.environ["GITHUB_ENV"], "a") as env:
    print(f"SIMULATOR_ID={udid}", file=env)
