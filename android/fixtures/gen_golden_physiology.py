import json, math
# Faithful Python mirror of Physiology.swift -> emits fixtures/golden/physiology.json
# Self-checked against values asserted in Swift MetricsTests/ActivityTests/DeepAnalysisTier3Tests.

def tanakaHRmax(age): return 208 - 0.7*age
def karvonenHRR(hr,hrMax,hrRest): return (hr-hrRest)/(hrMax-hrRest)
def banisterTRIMP(dtMin,hrr,male):
    x=max(0,min(1,hrr)); factor=0.64*math.exp(1.92*x) if male else 0.86*math.exp(1.67*x)
    return max(0,dtMin)*x*factor
def karvonenZone(hr,hrMax,hrRest):
    r=karvonenHRR(hr,hrMax,hrRest)
    if r<0.5: return 0
    if r>=1.0: return 4
    return int((r-0.5)/0.1)+1
def uthVO2max(hrMax,hrRest): return 15.3*hrMax/hrRest
def kcalPerMin(hr,weightKg,age,male=True):
    v=(-55.0969+0.6309*hr+0.1988*weightKg+0.2017*age) if male else (-20.4022+0.4472*hr-0.1263*weightKg+0.0740*age)
    return max(0,v/4.184)
def mifflinBMR(weightKg,heightCm,age,male): return 10*weightKg+6.25*heightCm-5*age+(5 if male else -161)
def katchMcArdleBMR(weightKg,bodyFatPct):
    lbm=weightKg*(1-bodyFatPct/100); return 370+21.6*lbm
def epocKcal(strain,activeKcal):
    frac=min(0.15,max(0.03,0.03+strain/21*0.12)); return max(0,activeKcal*frac)
ACCEL_MET_GAIN=20.0
def branchedKcalPerMin(hr,accelG,weightKg,heightCm,age,male,hrMax,hrRest):
    rmr=mifflinBMR(weightKg,heightCm,age,male)/1440
    hrEE=max(rmr,kcalPerMin(hr,weightKg,age,male))
    if accelG is not None:
        mets=min(10,max(0,ACCEL_MET_GAIN*accelG)); accEE=rmr*(1+mets)
    else: accEE=hrEE
    hrr=max(0,min(1,(hr-hrRest)/(hrMax-hrRest)))
    w=max(0,min(1,(hrr-0.30)/(0.50-0.30)))
    return w*hrEE+(1-w)*accEE
_MET={"Run":9.0,"Bike":7.0,"Walk":3.5,"Strength":5.0,"HIIT":8.0,"Cardio":7.0,"Yoga":2.5,"Swim":8.0}
def metForActivity(t): return _MET.get(t,6.0)
def metKcal(t,weightKg,minutes): return metForActivity(t)*3.5*weightKg/200*max(0,minutes)
HR_UNRELIABLE={"Strength","Yoga"}
def reconcileSessionKcal(hrKcal,t,weightKg,minutes,avgHRR):
    if t in HR_UNRELIABLE: return {"kcal":metKcal(t,weightKg,minutes),"method":"MET"}
    if avgHRR>=0.30: return {"kcal":hrKcal,"method":"HR"}
    return {"kcal":metKcal(t,weightKg,minutes),"method":"MET"}
def stepsKcal(steps,weightKg,heightCm):
    strideM=heightCm/100*0.414; km=max(0,steps)*strideM/1000; return km*weightKg*0.74
def energyBalance(expended,intake,weightKg):
    bal=intake-expended; kgWk=bal*7/7700; lbWk=bal*7/3500; safe=weightKg*0.01
    if bal<=-250: status="deficit_aggressive" if (-kgWk>safe or bal<-1000) else "deficit_healthy"
    elif bal>=250: status="surplus"
    else: status="maintenance"
    return {"balance":bal,"kgPerWeek":kgWk,"lbPerWeek":lbWk,"status":status}
def recoveryHours(strain,recovery):
    factor=1.3-recovery/100*0.8; return float(round(min(72,max(0,strain)*2.2*factor)))
def trainingEffect(s):
    return "Overreaching" if s>=18 else ("Highly improving" if s>=14 else ("Improving" if s>=10 else ("Maintaining" if s>=5 else "Minor")))
def strainBand(s):
    return "All-out" if s>=18 else ("High" if s>=14 else ("Moderate" if s>=10 else "Light"))
def teAerobic(z):
    if len(z)<5: return 0.0
    return min(5,(z[1]+2*z[2]+3*z[3]+z[4])/30)
def teAnaerobic(z):
    if len(z)<5: return 0.0
    return min(5,(z[3]+3*z[4])/8)
def autonomicBalance(sd1,sd2):
    if sd2<=0: return {"ratio":0.0,"label":"-"}
    r=sd1/sd2; return {"ratio":r,"label":"Parasympathetic (recovery)" if r>=0.5 else ("Balanced" if r>=0.3 else "Sympathetic (stress)")}
def fitnessAgeBreakdown(vo2max,rhr,bodyFatPct,smi,measured,age,male):
    base=38.0 if male else 33.0; slope=0.325 if male else 0.30
    vo2BaselineAge=20+(base-vo2max)/slope; fa=vo2BaselineAge; terms=[]
    if rhr is not None:
        d=(rhr-60)*0.08; fa+=d; terms.append({"key":"rhr","inputValue":rhr,"deltaYears":d,"measured":True})
    if bodyFatPct is not None:
        d=(bodyFatPct-(18.0 if male else 25.0))*0.15; fa+=d; terms.append({"key":"fat","inputValue":bodyFatPct,"deltaYears":d,"measured":measured})
    if smi is not None:
        ref=8.5 if male else 6.5; d=(ref-smi)*1.5; fa+=d; terms.append({"key":"muscle","inputValue":smi,"deltaYears":d,"measured":measured})
    return {"fitnessAge":min(85,max(18,fa)),"chronoAge":age,"vo2":vo2max,"vo2BaselineAge":vo2BaselineAge,"terms":terms}

# ---- self-check vs Swift-asserted values ----
pc=[]
def pchk(n,g,e,t): pc.append((n,abs(g-e)<=t,g,e))
pchk("tanaka(25)",tanakaHRmax(25),190.5,1e-9)
pchk("karvonenHRR(140,190.5,53)",karvonenHRR(140,190.5,53),0.632727,1e-5)
pchk("uthVO2(190.5,53)",uthVO2max(190.5,53),54.993396,1e-5)
assert karvonenZone(140,190.5,53)==2 and karvonenZone(53,190.5,53)==0 and karvonenZone(200,190.5,53)==4
assert strainBand(5)=="Light" and strainBand(12)=="Moderate" and strainBand(15)=="High" and strainBand(19)=="All-out"
assert trainingEffect(3)=="Minor" and trainingEffect(12)=="Improving" and trainingEffect(19)=="Overreaching"
assert autonomicBalance(40,50)["label"]=="Parasympathetic (recovery)" and autonomicBalance(10,60)["label"]=="Sympathetic (stress)" and autonomicBalance(10,0)["ratio"]==0
print("=== PHYSIOLOGY self-check ===")
for n,ok,g,e in pc: print(f"  [{'OK' if ok else 'FAIL'}] {n}: {g!r} vs {e!r}")
print("  [OK] zone/strainBand/trainingEffect/autonomicBalance asserts passed")
if not all(c[1] for c in pc): raise SystemExit("Physiology mirror NOT faithful")

phys=[]
def C(fn,args,expected): phys.append({"fn":fn,"args":args,"expected":expected})
C("tanakaHRmax",{"age":25},tanakaHRmax(25)); C("tanakaHRmax",{"age":40},tanakaHRmax(40))
C("karvonenHRR",{"hr":140,"hrMax":190.5,"hrRest":53},karvonenHRR(140,190.5,53))
C("karvonenZone",{"hr":140,"hrMax":190.5,"hrRest":53},karvonenZone(140,190.5,53))
C("karvonenZone",{"hr":53,"hrMax":190.5,"hrRest":53},karvonenZone(53,190.5,53))
C("karvonenZone",{"hr":200,"hrMax":190.5,"hrRest":53},karvonenZone(200,190.5,53))
C("banisterTRIMP",{"dtMin":30,"hrr":0.6,"male":True},banisterTRIMP(30,0.6,True))
C("banisterTRIMP",{"dtMin":30,"hrr":0.6,"male":False},banisterTRIMP(30,0.6,False))
C("uthVO2max",{"hrMax":190.5,"hrRest":53},uthVO2max(190.5,53))
C("kcalPerMin",{"hr":140,"weightKg":80,"age":30,"male":True},kcalPerMin(140,80,30,True))
C("kcalPerMin",{"hr":140,"weightKg":80,"age":30,"male":False},kcalPerMin(140,80,30,False))
C("mifflinBMR",{"weightKg":83,"heightCm":183,"age":25,"male":True},mifflinBMR(83,183,25,True))
C("katchMcArdleBMR",{"weightKg":83,"bodyFatPct":12},katchMcArdleBMR(83,12))
C("epocKcal",{"strain":12,"activeKcal":600},epocKcal(12,600))
C("branchedKcalPerMin",{"hr":140,"accelG":0.2,"weightKg":80,"heightCm":180,"age":30,"male":True,"hrMax":190.5,"hrRest":53},branchedKcalPerMin(140,0.2,80,180,30,True,190.5,53))
C("branchedKcalPerMin",{"hr":140,"accelG":None,"weightKg":80,"heightCm":180,"age":30,"male":True,"hrMax":190.5,"hrRest":53},branchedKcalPerMin(140,None,80,180,30,True,190.5,53))
C("metKcal",{"type":"Run","weightKg":80,"minutes":40},metKcal("Run",80,40))
C("reconcileSessionKcal",{"hrKcal":500,"type":"Run","weightKg":80,"minutes":40,"avgHRR":0.4},reconcileSessionKcal(500,"Run",80,40,0.4))
C("reconcileSessionKcal",{"hrKcal":500,"type":"Strength","weightKg":80,"minutes":40,"avgHRR":0.4},reconcileSessionKcal(500,"Strength",80,40,0.4))
C("reconcileSessionKcal",{"hrKcal":500,"type":"Run","weightKg":80,"minutes":40,"avgHRR":0.2},reconcileSessionKcal(500,"Run",80,40,0.2))
C("stepsKcal",{"steps":10000,"weightKg":80,"heightCm":180},stepsKcal(10000,80,180))
C("energyBalance",{"expended":2500,"intake":2000,"weightKg":80},energyBalance(2500,2000,80))
C("energyBalance",{"expended":2000,"intake":2400,"weightKg":80},energyBalance(2000,2400,80))
C("recoveryHours",{"strain":12,"recovery":40},recoveryHours(12,40))
C("trainingEffectAerobic",{"zoneMin":[10,20,15,5,2]},teAerobic([10,20,15,5,2]))
C("trainingEffectAnaerobic",{"zoneMin":[10,20,15,5,2]},teAnaerobic([10,20,15,5,2]))
C("autonomicBalance",{"sd1":40,"sd2":50},autonomicBalance(40,50))
C("autonomicBalance",{"sd1":10,"sd2":0},autonomicBalance(10,0))
C("fitnessAgeBreakdown",{"vo2max":30,"rhr":50,"bodyFatPct":28,"smi":6.5,"measured":False,"age":30,"male":True},fitnessAgeBreakdown(30,50,28,6.5,False,30,True))
with open("fixtures/golden/physiology.json","w") as f: json.dump({"tolerance":1e-9,"cases":phys},f,indent=2)
print(f"wrote fixtures/golden/physiology.json ({len(phys)} cases)")
