import json, math
# Faithful Python mirror of NapDetector.swift -> fixtures/golden/napdetector.json
# Replays the deterministic scenarios from NapDetectorTests; self-checked vs their assertions.

def _round_half_away(x):  # Swift Double.rounded() = half-away-from-zero (x>=0 here)
    return math.floor(x + 0.5)

def hrVolatility(hr, window=10):
    xs = [v for v in hr if v > 0]
    if len(xs) < 2: return 0.0
    def sd(a):
        m = sum(a)/len(a)
        return math.sqrt(sum((v-m)*(v-m) for v in a)/len(a))
    if len(xs) <= window: return sd(xs)
    sds = []
    for i in range(0, len(xs)-window+1): sds.append(sd(xs[i:i+window]))
    sds.sort()
    return sds[len(sds)//2]

def detect(rows, restHR, minMin=20, stillSteps=3, hrMargin=10, gapTol=3,
           minHRDrop=0, preWindowMin=12, maxHRVolatility=0, exclude=None):
    exclude = exclude or []
    rows = sorted(rows, key=lambda r: r["ts"])
    if len(rows) < minMin: return []
    quiet = [False]*len(rows)
    for i in range(len(rows)):
        mv = 0 if i == 0 else max(0, rows[i]["steps"] - rows[i-1]["steps"])
        quiet[i] = rows[i]["hr"] > 0 and mv <= stillSteps and rows[i]["hr"] <= restHR + hrMargin
    naps = []; i = 0
    while i < len(rows):
        if not quiet[i]: i += 1; continue
        j = i; lastQuiet = i; gap = 0
        while j + 1 < len(rows):
            j += 1
            if quiet[j]: lastQuiet = j; gap = 0
            else:
                gap += 1
                if gap > gapTol: break
        s = rows[i]["ts"]; e = rows[lastQuiet]["ts"] + 60
        overlaps = any(s < w["end"] and e > w["start"] for w in exclude)
        if int((e - s)//60) >= minMin and not overlaps:
            hrs = [rows[k]["hr"] for k in range(i, lastQuiet+1) if rows[k]["hr"] > 0]
            runAvg = 0.0 if not hrs else sum(hrs)/len(hrs)
            keep = True; conf = "high"; vol = 0.0
            if minHRDrop > 0 or maxHRVolatility > 0:
                droppedEnough = True
                if minHRDrop > 0:
                    preStart = max(0, i - preWindowMin)
                    preHRs = [rows[k]["hr"] for k in range(preStart, i) if rows[k]["hr"] > 0]
                    preAvg = None if not preHRs else sum(preHRs)/len(preHRs)
                    droppedEnough = True if preAvg is None else (runAvg <= preAvg - minHRDrop)
                clearlyAsleep = runAvg > 0 and runAvg <= restHR + 3
                stable = True; volOK = True
                if maxHRVolatility > 0:
                    vol = hrVolatility(hrs)
                    stable = vol <= maxHRVolatility
                    volOK = vol <= maxHRVolatility * 2
                keep = (droppedEnough or clearlyAsleep) and volOK
                conf = "high" if (droppedEnough and stable) else "low"
            if keep:
                naps.append({"start": s, "end": e, "avgHR": int(_round_half_away(runAvg)),
                             "confidence": conf, "hrVolatility": vol,
                             "durationMin": max(0, int((e - s)//60))})
        i = lastQuiet + 1
    return naps

cases = []
def case(name, rows, params, expected_naps):
    cases.append({"name": name, "rows": rows, "params": params, "expected": expected_naps})

# scenario builders mirror the Swift tests exactly
def build(base, n, predicate_hr, walk_when_not):
    rows = []; steps = 0
    for i in range(n):
        hr, isq = predicate_hr(i)
        if not isq and walk_when_not: steps += 25
        rows.append({"ts": base + i*60.0, "hr": float(hr), "steps": steps})
    return rows

# 1: detects 25-min nap
r = build(1_000_000.0, 120, lambda i: (54 if (60<=i<85) else 85, 60<=i<85), True)
o = detect(r, restHR=52); assert len(o)==1 and 24<=o[0]["durationMin"]<=26 and abs(o[0]["avgHR"]-54)<=1
case("detects_25min", r, {"restHR":52}, o)
# 2: ignores short still
r = build(2_000_000.0, 60, lambda i: (54 if (20<=i<30) else 85, 20<=i<30), True)
o = detect(r, restHR=52); assert o==[]
case("ignores_short", r, {"restHR":52}, o)
# 3: still but high HR
r = [{"ts":3_000_000.0+i*60.0,"hr":72.0,"steps":0} for i in range(60)]
o = detect(r, restHR=52); assert o==[]
case("still_high_hr", r, {"restHR":52}, o)
# 4: excludes logged workout
r = build(4_000_000.0, 120, lambda i: (54 if (60<=i<85) else 85, 60<=i<85), True)
excl = [{"start":4_000_000.0+60*60,"end":4_000_000.0+85*60}]
o = detect(r, restHR=52, exclude=excl); assert o==[]
case("excludes_workout", r, {"restHR":52,"exclude":excl}, o)
# 5a: rejects awake-sedentary just above resting
r = build(5_000_000.0, 120, lambda i: (63 if (60<=i<85) else 88, 60<=i<85), True)
o = detect(r, restHR=52); assert o==[]
case("rejects_awake_above_rest", r, {"restHR":52}, o)
# 5b: one bpm lower -> caught
r2 = [{"ts":x["ts"],"hr":(61.0 if x["hr"]==63 else x["hr"]),"steps":x["steps"]} for x in r]
o = detect(r2, restHR=52); assert len(o)==1
case("nap_within_band", r2, {"restHR":52}, o)
# 6a: rejects still without HR drop (gate on)
r = build(7_000_000.0, 120, lambda i: (60, 60<=i<90), True)
o = detect(r, restHR=55, minHRDrop=5); assert o==[]
case("rejects_no_drop_gate_on", r, {"restHR":55,"minHRDrop":5}, o)
# 6b: gate off -> old behavior (1)
o = detect(r, restHR=55); assert len(o)==1
case("no_drop_gate_off", r, {"restHR":55}, o)
# 7: accepts nap with HR drop
r = build(8_000_000.0, 120, lambda i: (56 if (60<=i<90) else 76, 60<=i<90), True)
o = detect(r, restHR=55, minHRDrop=5); assert len(o)==1
case("accepts_with_drop", r, {"restHR":55,"minHRDrop":5}, o)
# 8: low confidence when HR wanders
def wander(i):
    if 60<=i<95: return ((50 if i%2==0 else 64), True)
    return (88, False)
r = build(9_000_000.0, 120, wander, True)
o = detect(r, restHR=55, minHRDrop=5, maxHRVolatility=6); assert len(o)==1 and o[0]["confidence"]=="low"
case("low_conf_wander", r, {"restHR":55,"minHRDrop":5,"maxHRVolatility":6}, o)
# 9: high confidence stable+dropped
r = build(10_000_000.0, 120, lambda i: (56 if (60<=i<95) else 88, 60<=i<95), True)
o = detect(r, restHR=55, minHRDrop=5, maxHRVolatility=6); assert len(o)==1 and o[0]["confidence"]=="high"
case("high_conf_stable", r, {"restHR":55,"minHRDrop":5,"maxHRVolatility":6}, o)
# 10a: post-wake refractory excludes
r = build(6_000_000.0, 120, lambda i: (56 if (6<=i<31) else 84, 6<=i<31), True)
refr = [{"start":6_000_000.0,"end":6_000_000.0+90*60}]
o = detect(r, restHR=52, exclude=refr); assert o==[]
case("refractory_excludes", r, {"restHR":52,"exclude":refr}, o)
# 10b: without refractory -> 1
o = detect(r, restHR=52); assert len(o)==1
case("refractory_off", r, {"restHR":52}, o)

# hrVolatility direct cases
vol_cases = [
    {"hr":[60,60,60,60,60], "expected": hrVolatility([60,60,60,60,60])},
    {"hr":[50,64,50,64,50,64], "expected": hrVolatility([50,64,50,64,50,64])},
]
assert vol_cases[0]["expected"]==0 and vol_cases[1]["expected"]>5

print("=== NAPDETECTOR self-check ===")
for c in cases: print(f"  [OK] {c['name']}: naps={len(c['expected'])}" + (f" conf={c['expected'][0]['confidence']}" if c['expected'] else ""))
print(f"  [OK] hrVolatility: const={vol_cases[0]['expected']}, alt={vol_cases[1]['expected']:.4f}")
with open("fixtures/golden/napdetector.json","w") as f:
    json.dump({"tolerance":1e-9,"detect_cases":cases,"volatility_cases":vol_cases}, f, indent=2)
print(f"wrote fixtures/golden/napdetector.json ({len(cases)} detect + {len(vol_cases)} volatility cases)")
