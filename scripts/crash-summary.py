#!/usr/bin/env python3
"""Prints the gist of each Redline crash report into the job log: exception, termination reason and the
crashed thread's frames. Artifacts can't always be fetched, the log always can. Never fails."""
import json
import sys
from pathlib import Path

for path in sys.argv[1:]:
    try:
        text = Path(path).read_text(errors="replace")
        if "Redline" not in text[:4000]:
            continue
        header, _, body = text.partition("\n")
        report = json.loads(body)
        print(f"== Crash report {Path(path).name}")
        print("exception:", json.dumps(report.get("exception")))
        print("termination:", json.dumps(report.get("termination"))[:800])
        if report.get("asi"):
            print("asi:", json.dumps(report.get("asi"))[:1500])
        images = report.get("usedImages", [])
        for thread in report.get("threads", []):
            if not thread.get("triggered"):
                continue
            for frame in thread.get("frames", [])[:40]:
                image = images[frame.get("imageIndex", 0)].get("name", "?") if images else "?"
                symbol = frame.get("symbol", "?")
                location = f" {frame.get('sourceFile')}:{frame.get('sourceLine')}" if frame.get("sourceFile") else ""
                print(f"  {image} {symbol}{location}")
    except Exception as error:  # noqa: BLE001
        print(f"(could not read {path}: {error})")
