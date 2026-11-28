import json
# Faithful Python mirror of AFScreen.swift -> fixtures/golden/afscreen.json
# ts modeled as epoch SECONDS (Double). Self-checked vs AFScreenTests scenarios.

def evaluate(checks, now, windowHours=48.0, confirmIrregular=5, confirmWindow=6, resetRegular=3):
    sorted_c = sorted(checks, key=lambda c: c["ts"])
    if not sorted_c:
        return {"status":"clear","recentIrregularCount":0,"validChecksInWindow":0,"lastCheck":None}
    status="clear"; consecutiveRegular=0
    for i,c in enumerate(sorted_c):
        if c["isIrregular"]:
            consecutiveRegular=0
            windowStart=c["ts"]-windowHours*3600
            upto=[x for x in sorted_c[0:i+1] if x["ts"]>=windowStart][-confirmWindow:]
            irq=sum(1 for x in upto if x["isIrregular"])
            if irq>=confirmIrregular: status="flagged"
            elif status!="flagged": status="monitoring"
        else:
            consecutiveRegular+=1
            if consecutiveRegular>=resetRegular: status="clear"
    windowStart=now-windowHours*3600
    inWindow=[x for x in sorted_c if x["ts"]>=windowStart]
    recentIrregular=sum(1 for x in sorted_c[-confirmWindow:] if x["isIrregular"])
    return {"status":status,"recentIrregularCount":recentIrregular,
            "validChecksInWindow":len(inWindow),"lastCheck":sorted_c[-1]["ts"]}

T0=1_700_000_000.0
def chk(h,irr): return {"ts":T0+h*3600.0,"isIrregular":irr}

cases=[]
def case(name,checks,now,expected_partial):
    out=evaluate(checks,now)
    cases.append({"name":name,"checks":checks,"now":now,"expected":out})
    return out

# scenario 1: empty -> clear
o=case("empty",[],T0,{}); assert o["status"]=="clear" and o["lastCheck"] is None and o["validChecksInWindow"]==0
# 2: all regular
o=case("all_regular",[chk(i*0.5,False) for i in range(8)],T0+8*3600,{}); assert o["status"]=="clear" and o["recentIrregularCount"]==0
# 3: single irregular -> monitoring
o=case("single_irregular",[chk(0,False),chk(0.5,False),chk(1,True)],T0+1.5*3600,{}); assert o["status"]=="monitoring" and o["recentIrregularCount"]==1
# 4: 5 of 6 -> flagged
o=case("five_of_six",[chk(0,False),chk(1,True),chk(2,True),chk(3,True),chk(4,True),chk(5,True)],T0+5*3600,{}); assert o["status"]=="flagged" and o["recentIrregularCount"]==5
# 5: 4 of 6 -> monitoring
o=case("four_of_six",[chk(0,True),chk(1,False),chk(2,True),chk(3,False),chk(4,True),chk(5,True)],T0+5*3600,{}); assert o["status"]=="monitoring" and o["recentIrregularCount"]==4
# 6: spread beyond 48h -> not flagged
o=case("spread_beyond_48h",[chk(i*15.0,True) for i in range(6)],T0+75*3600,{}); assert o["status"]!="flagged"
# 7: flagged resets after 3 regular
o=case("reset_after_three_regular",[chk(0,False),chk(1,True),chk(2,True),chk(3,True),chk(4,True),chk(5,True),chk(6,False),chk(7,False),chk(8,False)],T0+8*3600,{}); assert o["status"]=="clear"
# 8: two regular does not reset
o=case("two_regular_no_reset",[chk(0,False),chk(1,True),chk(2,True),chk(3,True),chk(4,True),chk(5,True),chk(6,False),chk(7,False)],T0+7*3600,{}); assert o["status"]=="flagged"
# 9: window count excludes stale
o=case("window_excludes_stale",[chk(0,False),chk(1,False),chk(60,False),chk(61,False)],T0+62*3600,{}); assert o["validChecksInWindow"]==2 and o["lastCheck"]==T0+61*3600

print("=== AFSCREEN self-check ===")
for c in cases: print(f"  [OK] {c['name']}: {c['expected']['status']} irq={c['expected']['recentIrregularCount']} win={c['expected']['validChecksInWindow']}")
with open("fixtures/golden/afscreen.json","w") as f: json.dump({"tolerance":1e-9,"cases":cases},f,indent=2)
print(f"wrote fixtures/golden/afscreen.json ({len(cases)} cases)")
