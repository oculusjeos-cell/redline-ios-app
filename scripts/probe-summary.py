# Heaviest main thread call path (greedy) from macOS `sample` files, deepest frames only, grouped.
import re, sys
from collections import Counter
from pathlib import Path
seen = Counter(); example = {}
for f in sorted(Path(sys.argv[1]).glob("sample-*.txt")):
    text = f.read_text(errors="replace")
    m = re.search(r"Call graph:\n(.*?)\n\n", text, re.S)
    if not m: continue
    rows = []
    for l in m.group(1).splitlines():
        mm = re.match(r"([\s+!:|]*)(\d+) (.*)", l)
        if mm: rows.append((len(mm.group(1)), int(mm.group(2)), mm.group(3)))
    # main thread: rows from 0 until the next row at depth of row 0
    end = next((i for i in range(1, len(rows)) if rows[i][0] <= rows[0][0]), len(rows))
    rows = rows[:end]
    i, path = 0, []
    while True:
        d = rows[i][0]
        kids = []
        j = i + 1
        while j < len(rows) and rows[j][0] > d:
            if not kids or rows[j][0] == rows[kids[0]][0]:
                kids.append(j)
            j += 1
        if not kids: break
        i = max(kids, key=lambda k: rows[k][1])
        path.append(re.sub(r"\s+\[0x[0-9a-f]+\]", "", rows[i][2])[:120])
    if any("mach_msg2_trap" in p for p in path[-2:]): continue
    key = tuple(p for p in path if "Redline" in p or "SwiftUI" in p or "AXElement" in p or "Accessib" in p)[-6:]
    seen[key] += 1; example[key] = path
for key, n in seen.most_common(2):
    print(f"== busy samples: {n}")
    for p in example[key][-22:]: print("   ", p)
