"""Require every discovered Xcode test on each pass, with no skipped cases."""
import json
import os
from pathlib import Path
import re
import sys


def validate(folder, iteration):
    summary = json.loads((folder / "summary.json").read_bytes())
    requested = os.getenv("DOKA_SIMULATOR_MODEL")
    if requested:
        devices = summary["devicesAndConfigurations"]
        if len(devices) != 1 or devices[0]["device"]["modelName"] != requested:
            raise SystemExit(f"::error::Pass {iteration}: missing requested model {requested}")
    for field in ("failedTests", "skippedTests", "expectedFailures"):
        if summary.get(field) != 0:
            raise SystemExit(f"::error::Pass {iteration}: {field} = {summary.get(field)}")
    count = summary.get("passedTests", 0)
    if summary.get("result") != "Passed" or count < 65 or summary.get("totalTestCount") != count:
        raise SystemExit(f"::error::Pass {iteration}: incomplete XCTest result ({count} passed)")
    log = (folder / "tests.txt").read_text(encoding="utf8", errors="replace")
    cases = sorted(re.findall(r"Test Case '([^']+)' passed", log))
    if len(cases) != count or len(set(cases)) != count or re.search(r"Test Case '[^']+' failed", log):
        raise SystemExit(f"::error::Expected {count} passing cases, found {len(cases)}")
    if log.count("Romy framing passed: half, close, full, half") != 1:
        raise SystemExit("::error::Missing the return to the original half-length framing")
    if iteration > 1:
        previous = (folder.parent / "cases.txt").read_text(encoding="utf8").splitlines()
        if cases != previous:
            raise SystemExit("::error::Test selection changed between passes")
    (folder / "cases.txt").write_text("\n".join(cases) + "\n", encoding="utf8")
    print(f"Pass {iteration}: {count} distinct tests passed, no skips.")


if __name__ == "__main__":
    validate(Path(sys.argv[1]), int(sys.argv[2]))
