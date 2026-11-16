import re, sys
path = "WhoopCore/Sources/WhoopUI/Localization.swift"
text = open(path, encoding="utf-8").read()
# match a leading-quoted dict key:  "<key>": "<val>"  (key may contain escaped quotes)
keys = []
for m in re.finditer(r'^\s*"((?:[^"\\]|\\.)*)"\s*:', text, re.M):
    keys.append(m.group(1))
from collections import Counter
c = Counter(keys)
dups = {k: n for k, n in c.items() if n > 1}
print(f"total keys: {len(keys)}  unique: {len(c)}")
if dups:
    print("DUPLICATES:")
    for k, n in dups.items():
        print(f"  [{n}] {k!r}")
    sys.exit(1)
print("no duplicates")
