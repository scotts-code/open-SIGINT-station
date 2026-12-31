#!/usr/bin/env python3
# open-SIGINT-station
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Print what macOS wrote about programs that crashed, for the build log.

"Exited with unexpected signal code 6" says that a test program crashed, not
where. The system's crash report has the call stack.
"""
import json
import sys
import time
from pathlib import Path

FOLDER = Path.home() / "Library/Logs/DiagnosticReports"


def frames(entries, images, most):
    for number, frame in enumerate(entries[:most]):
        index = frame.get("imageIndex", -1)
        image = images[index].get("name", "?") if 0 <= index < len(images) else "?"
        place = frame.get("symbol") or hex(frame.get("imageOffset", 0))
        if frame.get("sourceFile"):
            place += f" ({frame['sourceFile']}:{frame.get('sourceLine', '?')})"
        yield f"    {number:2} {image}  {place}"


def describe(text):
    """The parts of an .ips report that show the cause."""
    body = json.loads(text.split("\n", 1)[1])
    images = body.get("usedImages", [])
    lines = [f"{key}: {json.dumps(body[key])}" for key in ("procName", "captureTime", "exception", "termination", "asi") if key in body]
    if body.get("lastExceptionBacktrace"):
        lines += ["exception thrown at:", *frames(body["lastExceptionBacktrace"], images, 40)]
    for number, thread in enumerate(body.get("threads", [])):
        crashed = thread.get("triggered", False)
        lines.append(f"thread {number} {thread.get('queue') or thread.get('name') or ''}{' CRASHED' if crashed else ''}")
        lines += frames(thread.get("frames", []), images, 60 if crashed else 12)
    return "\n".join(lines)


def main(folder=FOLDER, wait=60):
    # The report can appear some seconds after the program has ended.
    deadline = time.monotonic() + wait
    while not (reports := sorted(folder.glob("*.ips"))) and time.monotonic() < deadline:
        time.sleep(5)
    if not reports:
        print("No crash reports.")
    for report in reports:
        print(f"=== {report.name}")
        text = report.read_text(errors="replace")
        try:
            print(describe(text))
        except (ValueError, IndexError, KeyError, TypeError, AttributeError):
            print(text[:20000])


if __name__ == "__main__":
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else FOLDER)
