"""Read-only Linux metrics for the private bookshelf server."""
import json
import shutil
import subprocess
import time
from datetime import date, timedelta
from functools import lru_cache
from pathlib import Path


def interface():
    routes = Path("/proc/net/route").read_text().splitlines()[1:]
    for line in routes:
        fields = line.split()
        if fields[1] == "00000000" and int(fields[3], 16) & 1:
            return fields[0]
    raise OSError("No default network interface")


def sample(device):
    # Linux includes guest ticks in user/nice. Count only the first eight fields.
    ticks = list(map(int, Path("/proc/stat").read_text().splitlines()[0].split()[1:9]))
    stats = Path("/sys/class/net") / device / "statistics"
    rx = int((stats / "rx_bytes").read_text())
    tx = int((stats / "tx_bytes").read_text())
    return time.monotonic(), sum(ticks), ticks[3] + ticks[4], rx, tx


def memory_usage():
    lines = Path("/proc/meminfo").read_text().splitlines()
    kb = {line.split(":")[0]: int(line.split()[1]) for line in lines}
    return 100 * (1 - kb["MemAvailable"] / kb["MemTotal"])


def history(data, today):
    """Calendar month on the server. A missing day must not appear as zero usage."""
    by_date = {date(**item["date"]): item for item in data["traffic"]["day"]}
    month = [row for day, row in by_date.items() if today.replace(day=1) <= day <= today]
    if not month:
        return None
    days = []
    for offset in reversed(range(30)):
        day = today - timedelta(days=offset)
        row = by_date.get(day, {})
        days.append({"date": day.isoformat(), "rx": row.get("rx"), "tx": row.get("tx")})
    return {
        "days": days, "quota": 2_000_000_000_000,
        "rx": sum(row["rx"] for row in month),
        "tx": sum(row["tx"] for row in month),
        "partial": len(month) < today.day or data.get("created", {}).get("date") == {
            "year": today.year, "month": today.month, "day": 1
        },
        "updatedAt": data["updated"]["timestamp"],
    }


@lru_cache(maxsize=1)
def read_history(device, today, minute):
    # Cache one vnStat query per minute, independent of the live sampling interval.
    try:
        output = subprocess.check_output(
            ["vnstat", "-i", device, "--json", "d", "31"],
            stderr=subprocess.DEVNULL, timeout=2,
        )
        data = json.loads(output)["interfaces"][0]
        if data["name"] == device:
            return history(data, today)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, TypeError):
        pass  # vnStat may not have collected the first interval yet.
    return None


def snapshot():
    device = interface()
    start, total, idle, rx, tx = sample(device)
    time.sleep(0.5)
    end, total2, idle2, rx2, tx2 = sample(device)
    elapsed = end - start
    if elapsed <= 0 or total2 <= total or rx2 < rx or tx2 < tx:
        raise OSError("Counters reset during sample")
    size, used, _ = shutil.disk_usage("/")
    return {
        "download": round((rx2 - rx) / elapsed),
        "upload": round((tx2 - tx) / elapsed),
        "cpu": min(100, max(0, 100 * (1 - (idle2 - idle) / (total2 - total)))),
        "memory": memory_usage(),
        "disk": 100 * used / size,
        "traffic": read_history(device, date.today(), int(time.monotonic() // 60)),
    }
