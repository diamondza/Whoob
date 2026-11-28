#!/usr/bin/env python3
"""Golden generator for HRV.metrics + HRV.baevskySI — mirrors WhoopCore/HRV.swift EXACTLY.
Self-checked against the Swift-asserted values in MetricsTests.swift, then emits hrv.json.

metrics(rr): rr>=3 else null. diff=rr[i+1]-rr[i]; rmssd=sqrt(mean(diff^2)); sdnn=popStd(rr);
             sd1=rmssd/sqrt(2); sd2=sqrt(max(0, 2*sdnn^2 - sd1^2)).
baevskySI(rr): rr>=20 else null. bin b = round_half_away(x/50)*50; mode = first bin to reach max count;
             Mo=mode/1000; AMo=100*modeCount/n; VR=(max-min)/1000; guard Mo>0 & VR>0;
             SI = round_half_away(AMo/(2*VR*Mo)) as int.  Swift .rounded() = round half AWAY from zero.
"""
import json, os, math

def rnd_half_away(x):  # Swift Double.rounded() for non-negative inputs
    return math.floor(x + 0.5)

def mean(x):
    return sum(x) / len(x)

def pop_std(x):
    m = mean(x)
    return math.sqrt(sum((v - m) ** 2 for v in x) / len(x))

def metrics(rr):
    if len(rr) < 3:
        return None
    diff = [rr[i + 1] - rr[i] for i in range(len(rr) - 1)]
    rmssd = math.sqrt(sum(d * d for d in diff) / len(diff))
    sdnn = pop_std(rr)
    sd1 = rmssd / math.sqrt(2.0)
    sd2 = math.sqrt(max(0.0, 2 * sdnn * sdnn - sd1 * sd1))
    return {"rmssd": rmssd, "sdnn": sdnn, "sd1": sd1, "sd2": sd2}

def baevsky(rr):
    if len(rr) < 20:
        return None
    hist = {}
    mode = 0.0
    mode_count = 0
    for x in rr:
        b = rnd_half_away(x / 50.0) * 50.0
        c = hist.get(b, 0) + 1
        hist[b] = c
        if c > mode_count:
            mode_count = c
            mode = b
    Mo = mode / 1000.0
    AMo = 100.0 * mode_count / len(rr)
    VR = (max(rr) - min(rr)) / 1000.0
    if not (Mo > 0 and VR > 0):
        return None
    return int(rnd_half_away(AMo / (2 * VR * Mo)))

ANCHOR = [800, 810, 790, 805, 795, 815, 785]
BAEVSKY = [750,755,760,800,805,810,795,790,850,840,800,805,
           760,750,800,795,810,800,755,805,800,790,800,810]

# self-check vs Swift-asserted values (MetricsTests.swift)
m = metrics(ANCHOR)
assert abs(m["rmssd"] - 18.8193163177) < 1e-9, m
assert abs(m["sdnn"] - 10.0) < 1e-9, m
assert abs(m["sd1"] - 13.3072661856) < 1e-9, m
assert abs(m["sd2"] - 4.7871355388) < 1e-9, m
assert metrics([800, 810]) is None
assert baevsky(BAEVSKY) == 417, baevsky(BAEVSKY)
assert baevsky([800, 810, 790]) is None
print("SELF-CHECK OK — HRV metrics + baevskySI match Swift-asserted values")

metrics_cases = [
    {"name": "anchor_7", "rr": ANCHOR, "expected": metrics(ANCHOR)},
    {"name": "too_few_2", "rr": [800, 810], "expected": None},
    {"name": "constant_5", "rr": [900, 900, 900, 900, 900], "expected": metrics([900.0]*5)},
    {"name": "varied_6", "rr": [700, 950, 720, 1010, 680, 990], "expected": metrics([700,950,720,1010,680,990])},
]
baevsky_cases = [
    {"name": "anchor_24", "rr": BAEVSKY, "expected": baevsky(BAEVSKY)},
    {"name": "too_few_3", "rr": [800, 810, 790], "expected": None},
    {"name": "uniform_20", "rr": [800]*20, "expected": baevsky([800]*20)},
]
doc = {"tolerance": 1e-9, "metrics_cases": metrics_cases, "baevsky_cases": baevsky_cases}
path = os.path.join(os.path.dirname(__file__), "golden", "hrv.json")
with open(path, "w") as f:
    json.dump(doc, f, indent=2)
print("wrote", path, "| baevsky uniform_20 =", baevsky([800]*20), "| constant_5 metrics =", metrics([900.0]*5))
