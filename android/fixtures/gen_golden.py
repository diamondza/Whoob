import json, math

# ---- Faithful Python mirror of WhoopCore Swift (Baseline.swift / Scores.swift / RecoveryEngine.swift) ----
class RollingBaseline:
    def __init__(self, alpha=0.25):
        self.alpha=alpha; self.n=0; self.mean=0.0; self.variance=0.0
    @property
    def sd(self): return math.sqrt(self.variance)
    @property
    def ready(self): return self.n>=7
    def update(self,x):
        self.n+=1
        if self.n==1: self.mean=x; self.variance=0.0; return
        d=x-self.mean
        self.mean+=self.alpha*d
        self.variance=(1-self.alpha)*(self.variance+self.alpha*d*d)
    def z(self,x):
        return ((x-self.mean)/self.sd) if (self.ready and self.sd>0) else None

def phi(s): return 0.5*(1+math.erf(s/math.sqrt(2.0)))
def recovery(zHRV,zRHR,zRR,zSleep,weights=(0.55,0.20,0.10,0.15)):
    w=weights if len(weights)>=4 else (0.55,0.20,0.10,0.15)
    return 100*phi(w[0]*zHRV - w[1]*zRHR - w[2]*zRR + w[3]*zSleep)
def strain(trimp,tau): return 21*(1-math.exp(-trimp/tau))
def calibrateTau(whoopStrain,trimp): return -trimp/math.log(1-whoopStrain/21)
def performanceModel(loads,ctlTau=42,atlTau=7):
    kc=math.exp(-1/ctlTau); ka=math.exp(-1/atlTau); ctl=0.0; atl=0.0; out=[]
    for L in loads:
        ctl=ctl*kc+L*(1-kc); atl=atl*ka+L*(1-ka)
        out.append({"ctl":ctl,"atl":atl,"tsb":ctl-atl})
    return out
def acwr(acute,chronic): return None if chronic==0 else acute/chronic
def readiness(rec,sleepScore,tsbNorm,illnessPenalty=0.0):
    return min(100,max(0,0.5*rec+0.3*sleepScore+0.2*tsbNorm-illnessPenalty))

# RecoveryEngine.process — folds tonight into baselines AFTER computing z (compare to history)
def process(state,hrv,rhr,resp,sleepScore,tsbNorm=50,illnessPenalty=0):
    lnHRV=math.log(max(hrv,1))
    zHRV=state['hrv'].z(lnHRV); zRHR=state['rhr'].z(rhr)
    zResp=state['resp'].z(resp) if resp is not None else None
    zSleep=state['sleep'].z(sleepScore) if sleepScore is not None else None
    state['hrv'].update(lnHRV); state['rhr'].update(rhr)
    if resp is not None: state['resp'].update(resp)
    if sleepScore is not None: state['sleep'].update(sleepScore)
    if zHRV is None or zRHR is None:
        return {"recovery":None,"readiness":None,"ready":False,"nights":state['hrv'].n}
    rec=recovery(zHRV,zRHR,zResp or 0,zSleep or 0,state['weights'])
    rdy=readiness(rec, sleepScore if sleepScore is not None else rec, tsbNorm, illnessPenalty)
    return {"recovery":rec,"readiness":rdy,"ready":True,"nights":state['hrv'].n}
def newstate(weights=(0.55,0.20,0.10,0.15)):
    return {'hrv':RollingBaseline(0.25),'rhr':RollingBaseline(0.25),
            'resp':RollingBaseline(0.25),'sleep':RollingBaseline(0.25),'weights':weights}

# ================= SELF-CHECK vs values asserted in Swift tests =================
checks=[]
def chk(name,got,exp,tol):
    ok=abs(got-exp)<=tol; checks.append((name,ok,got,exp))
    return ok
chk("phi(1)",phi(1),0.8413447461,1e-9)
chk("phi(0)",phi(0),0.5,1e-12)
chk("recovery(1,-1,-1,1)",recovery(1,-1,-1,1),84.134475,1e-4)
chk("recovery(0,0,0,0)",recovery(0,0,0,0),50,1e-9)
chk("recovery w=[0,1,0,0]",recovery(1,1,1,1,(0,1,0,0)),15.865525,1e-4)
chk("calibrateTau(12,130)",calibrateTau(12,130),153.428925,1e-4)
pm=performanceModel([0.9,3.3])
chk("pm ctl",pm[1]['ctl'],0.0983206927,1e-9)
chk("pm atl",pm[1]['atl'],0.5431634768,1e-9)
chk("pm tsb",pm[1]['tsb'],-0.4448427841,1e-9)
chk("readiness(80,80,50)",readiness(80,80,50),74,1e-9)
chk("strain(130,tau)->12",strain(130,calibrateTau(12,130)),12.0,1e-6)
allok=all(c[1] for c in checks)
print("=== SELF-CHECK vs Swift-asserted values ===")
for n,ok,g,e in checks: print(f"  [{'OK' if ok else 'FAIL'}] {n}: got={g!r} exp={e!r}")
print("ALL FAITHFUL:",allok)
if not allok: raise SystemExit("Python mirror NOT faithful — aborting fixture generation")

# ================= GENERATE GOLDEN FIXTURES =================
def rb_snapshot(b): return {"n":b.n,"mean":b.mean,"variance":b.variance,"sd":b.sd,"ready":b.ready}

# ---- scores.json ----
scores_cases=[]
def sc(fn,args,expected): scores_cases.append({"fn":fn,"args":args,"expected":expected})
sc("phi",{"s":0.0},phi(0.0)); sc("phi",{"s":1.0},phi(1.0)); sc("phi",{"s":-1.5},phi(-1.5)); sc("phi",{"s":2.3},phi(2.3))
sc("recovery",{"zHRV":1,"zRHR":-1,"zRR":-1,"zSleep":1},recovery(1,-1,-1,1))
sc("recovery",{"zHRV":0,"zRHR":0,"zRR":0,"zSleep":0},recovery(0,0,0,0))
sc("recovery",{"zHRV":-0.8,"zRHR":1.2,"zRR":0.5,"zSleep":-0.3},recovery(-0.8,1.2,0.5,-0.3))
sc("recovery_w",{"zHRV":1,"zRHR":1,"zRR":1,"zSleep":1,"weights":[1,0,0,0]},recovery(1,1,1,1,(1,0,0,0)))
sc("recovery_w",{"zHRV":1,"zRHR":1,"zRR":1,"zSleep":1,"weights":[0,1,0,0]},recovery(1,1,1,1,(0,1,0,0)))
sc("strain",{"trimp":130,"tau":153.42892514869774},strain(130,153.42892514869774))
sc("strain",{"trimp":50,"tau":100},strain(50,100))
sc("calibrateTau",{"whoopStrain":12,"trimp":130},calibrateTau(12,130))
sc("acwr",{"acute":12,"chronic":10},acwr(12,10))
sc("acwr",{"acute":10,"chronic":0},acwr(10,0))
sc("readiness",{"recovery":80,"sleepScore":80,"tsbNorm":50,"illnessPenalty":0},readiness(80,80,50))
sc("readiness",{"recovery":100,"sleepScore":100,"tsbNorm":100,"illnessPenalty":0},readiness(100,100,100))
sc("readiness",{"recovery":0,"sleepScore":0,"tsbNorm":0,"illnessPenalty":50},readiness(0,0,0,50))
pm=performanceModel([0.9,3.3]); scores_cases.append({"fn":"performanceModel","args":{"dailyLoads":[0.9,3.3]},"expected":pm})

# ---- baseline.json ----
baseline_cases=[]
# case 1: readiness gate sequence (6 obs not ready, z(60)=null; 7th ready, z(60)!=null)
b=RollingBaseline(0.25); seq=[50.0,52,48,51,49,53]; steps=[]
for v in seq: b.update(v); steps.append(rb_snapshot(b))
z6=b.z(60.0); b.update(47.0); s7=rb_snapshot(b); z7=b.z(60.0)
baseline_cases.append({"name":"readiness_gate","alpha":0.25,"updates":seq+[47.0],
    "after_each":steps+[s7],"z_query_at_n6":{"x":60.0,"z":z6},"z_query_at_n7":{"x":60.0,"z":z7}})
# case 2: constant -> sd 0 -> z null
b=RollingBaseline(0.25)
for _ in range(10): b.update(50.0)
baseline_cases.append({"name":"constant_zero_sd","alpha":0.25,"updates":[50.0]*10,
    "final":rb_snapshot(b),"z_query":{"x":50.0,"z":b.z(50.0)}})
# case 3: full sequence final mean/variance (alpha 0.25)
b=RollingBaseline(0.25); seq=[45.0,52,48,55,50,47,53]
for v in seq: b.update(v)
baseline_cases.append({"name":"varied7_alpha025","alpha":0.25,"updates":seq,"final":rb_snapshot(b),
    "z_query":{"x":50.0,"z":b.z(50.0)}})
# case 4: slow alpha 0.0645 (rhr-style)
b=RollingBaseline(0.0645); seq=[56.0,54,57,53,55,58,52,55,54,56]
for v in seq: b.update(v)
baseline_cases.append({"name":"slow_alpha00645","alpha":0.0645,"updates":seq,"final":rb_snapshot(b),
    "z_query":{"x":60.0,"z":b.z(60.0)}})

# ---- recovery_engine.json ----
re_cases=[]
# case A: warm-up then ready (mirrors RecoveryEngineTests.recoveryWarmsUpThenReady)
st=newstate(); hrvs=[45.0,52,48,55,50,47,53]; rhrs=[56.0,54,57,53,55,58,52]; results=[]
for i in range(7): results.append(process(st,hrvs[i],rhrs[i],None,None))
r8=process(st,50,55,None,None)
re_cases.append({"name":"warmup_then_ready","weights":[0.55,0.20,0.10,0.15],
    "nights":[{"hrv":hrvs[i],"rhr":rhrs[i],"resp":None,"sleepScore":None} for i in range(7)]+[{"hrv":50,"rhr":55,"resp":None,"sleepScore":None}],
    "results":results+[r8]})
# case B: good vs bad night after identical warm-up
def warmed():
    s=newstate(); h=[45.0,52,48,55,50,47,53]; r=[56.0,54,57,53,55,58,52]
    for i in range(7): process(s,h[i],r[i],None,None)
    return s
sg=warmed(); good=process(sg,70,49,None,None)
sb=warmed(); bad=process(sb,32,64,None,None)
re_cases.append({"name":"good_vs_bad","weights":[0.55,0.20,0.10,0.15],
    "good_night":{"hrv":70,"rhr":49},"good_result":good,
    "bad_night":{"hrv":32,"rhr":64},"bad_result":bad})
# case C: tuned weights [0,0,0,1] with resp+sleep (mirrors ScoresTests.recoveryEngineProcessUsesTunedWeights setup)
st=newstate((0,0,0,1))
for i in range(10):
    st['hrv'].update(math.log(48+(i%5))); st['rhr'].update(53+(i%4))
    st['resp'].update(13.5+(i%2)*0.5); st['sleep'].update(78+(i%5))
rC=process(st,70,62,14,90)
re_cases.append({"name":"tuned_weights_sleep_only","weights":[0,0,0,1],
    "prewarm_note":"10 manual baseline updates per ScoresTests; see spec",
    "night":{"hrv":70,"rhr":62,"resp":14,"sleepScore":90},"result":rC})

for name,obj in [("scores",{"tolerance":1e-9,"cases":scores_cases}),
                 ("baseline",{"tolerance":1e-9,"cases":baseline_cases}),
                 ("recovery_engine",{"tolerance":1e-9,"cases":re_cases})]:
    with open(f"fixtures/golden/{name}.json","w") as f: json.dump(obj,f,indent=2)
    print(f"wrote fixtures/golden/{name}.json ({len(obj['cases'])} cases)")
