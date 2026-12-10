# Prints the main thread's heaviest call path from macOS `sample` files, for the probe workflow.
import re, sys
from pathlib import Path
d = Path(sys.argv[1])
for f in sorted(d.glob("sample-*.txt")):
    text = f.read_text(errors="replace")
    m = re.search(r"Call graph:\n(.*?)\n\n", text, re.S)
    if not m: continue
    lines = m.group(1).splitlines()
    # first thread block is the main thread
    main = []
    for i, l in enumerate(lines):
        if i > 0 and re.match(r"\s{4}\d+ Thread_", l): break
        main.append(l)
    top = re.match(r"\s*(\d+)", main[0]); total = int(top.group(1)) if top else 1
    path = []
    for l in main[1:]:
        mm = re.match(r"([\s+!:|]*)(\d+) (.*)", l)
        if not mm: continue
        n = int(mm.group(2))
        if n >= total * 0.6:
            path.append((len(mm.group(1)), mm.group(3)[:110]))
    idle = any("mach_msg2_trap" in p[1] for p in path[-3:]) and any("CFRunLoopRun" in p[1] for p in path)
    print(f"== {f.name} total={total} idle={idle}")
    if not idle:
        for _, s in path[-14:]: print("   ", s)
