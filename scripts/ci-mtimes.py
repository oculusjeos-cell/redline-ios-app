#!/usr/bin/env python3
"""Lets CI reuse a cached simulator build.

A fresh checkout stamps every file with the current time, so Xcode would rebuild everything even with the
cached DerivedData in place. `stamp` sets every source file (and the generated project) back to a fixed
old time, except files whose content differs from the hashes recorded with the cache: only those look
newer than the cached products and compile again. `record` writes the hashes after a build.
"""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

OLD = 946_684_800  # 2000-01-01, older than any cached product


def files():
    tracked = subprocess.run(["git", "ls-files"], capture_output=True, text=True, check=True).stdout.split("\n")
    generated = [str(p) for p in Path("Redline.xcodeproj").rglob("*") if p.is_file()]
    return sorted({f for f in tracked + generated if f and Path(f).is_file()})


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    mode, manifest = sys.argv[1], Path(sys.argv[2])
    current = {f: digest(f) for f in files()}
    if mode == "record":
        manifest.parent.mkdir(parents=True, exist_ok=True)
        manifest.write_text(json.dumps(current, sort_keys=True))
        print(f"recorded {len(current)} file hashes")
        return
    cached = json.loads(manifest.read_text()) if manifest.is_file() else {}
    changed = [f for f, h in current.items() if cached.get(f) != h]
    for f in current:
        if f not in changed or not cached:
            os.utime(f, (OLD, OLD))
    print(f"cache manifest: {'found' if cached else 'none'}; {len(changed) if cached else 'all'} changed files compile again")
    for f in changed[:40] if cached else []:
        print("  changed:", f)


if __name__ == "__main__":
    main()
