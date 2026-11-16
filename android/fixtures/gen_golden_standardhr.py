#!/usr/bin/env python3
"""Golden generator for StandardHR.parse — the BLE Heart Rate Measurement (0x2A37) parser.
Mirrors EXACTLY the Swift onStandardHR parsing in WhoopBLE.swift (lines ~3722-3739):
  flags=d[0]; hr16=flags&1; hr = hr16 ? d[1]|d[2]<<8 : d[1]
  i = hr16 ? 3 : 2; if flags&0x08: i+=2   # energy expended field present
  while i+1 < len: ms=(d[i]|d[i+1]<<8)/1024*1000; if 300<ms<2000: rr.append(ms); i+=2
  (d.count < 2  -> no sample / null)
Expected values below are also hand-verified (see comments). Self-checks the mirror, then emits standardhr.json.
"""
import json, os

def parse(d):
    if len(d) < 2:
        return None
    flags = d[0]
    hr16 = (flags & 0x01) != 0
    hr = (d[1] | (d[2] << 8)) if hr16 else d[1]
    i = 3 if hr16 else 2
    if (flags & 0x08) != 0:
        i += 2
    rr = []
    while i + 1 < len(d):
        ms = (d[i] | (d[i + 1] << 8)) / 1024.0 * 1000.0
        if 300 < ms < 2000:
            rr.append(ms)
        i += 2
    return {"hr": hr, "rr": rr}

cases = [
    ("hr8_only",        [0x00, 0x3c]),                                  # hr=60, rr=[]
    ("hr16",            [0x01, 0x2c, 0x01]),                            # hr=300, rr=[]
    ("hr8_rr_filtered", [0x10, 0x3c, 0x00,0x04, 0x40,0x03, 0x00,0x01, 0x00,0x09]),  # rr 1024->1000(keep),832->812.5(keep),256->250(drop),2304->2250(drop)
    ("hr8_energy_rr",   [0x08, 0x3c, 0xE8,0x03, 0x00,0x04]),           # energy skipped, rr 1024->1000
    ("hr16_energy_rr",  [0x09, 0x2c,0x01, 0xff,0x00, 0x40,0x03]),      # hr=300, energy skipped, rr 832->812.5
    ("too_short",       [0x05]),                                        # null
    ("odd_trailing",    [0x00, 0x3c, 0x00,0x04, 0x10]),                # rr 1024->1000; trailing single byte ignored
    ("empty",           []),                                            # null
]

# hand-verified expectations (independent of the mirror) -> self-check
hand = {
    "hr8_only":        {"hr": 60, "rr": []},
    "hr16":            {"hr": 300, "rr": []},
    "hr8_rr_filtered": {"hr": 60, "rr": [1000.0, 812.5]},
    "hr8_energy_rr":   {"hr": 60, "rr": [1000.0]},
    "hr16_energy_rr":  {"hr": 300, "rr": [812.5]},
    "too_short":       None,
    "odd_trailing":    {"hr": 60, "rr": [1000.0]},
    "empty":           None,
}

out_cases = []
for name, d in cases:
    got = parse(d)
    assert got == hand[name], f"SELF-CHECK FAIL {name}: mirror={got} hand={hand[name]}"
    out_cases.append({"name": name, "bytes": d, "expected": got})

print("SELF-CHECK OK — all", len(cases), "cases mirror == hand-verified")
doc = {"tolerance": 1e-9, "cases": out_cases}
path = os.path.join(os.path.dirname(__file__), "golden", "standardhr.json")
with open(path, "w") as f:
    json.dump(doc, f, indent=2)
print("wrote", path)
