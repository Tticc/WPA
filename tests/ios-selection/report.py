"""Keep invalid gestures separate from successful extension and observed reversal."""
import os
from pathlib import Path
import re

log = Path("evidence/test.log")
if not log.exists():
    raise SystemExit("No test log")
text = log.read_text(errors="replace")
rows = re.findall(r"SELECTION_RESULT ([A-H]) (\w+) ([^\n]+)", text)
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    for case, status, copied in rows:
        print(f"- {case} **{status}** {copied}", file=summary)
with open(os.environ["GITHUB_OUTPUT"], "a") as output:
    print("result=" + " ".join(f"{case}:{status}" for case, status, _ in rows), file=output)
if {case for case, _, _ in rows} != set("ABCDEFGH"):
    for line in [line for line in text.splitlines() if "error:" in line][:5]:
        print("::error::" + line[:400])
    raise SystemExit("Incomplete control series")
if not any(status in ("extended", "reversed") for _, status, _ in rows):
    raise SystemExit("No confirmed handle movement. Inspect screenshots before interpreting results.")
