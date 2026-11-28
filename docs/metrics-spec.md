# METRICS × INDICATORS SPEC — WhoopLocal (pre-build gate)

Decided 2026-06-08. The authoritative "which indicator on which metric" spec, locked before building the
app UI. Pipeline/architecture: [`metrics-architecture.md`](metrics-architecture.md).

## Core principle — 2 time-layers, different indicator families
- **Layer A — Intraday / in-session** (per-second stream when connected): HR, motion, perfusion, PPG, skin-temp(sync).
  → moving average, intraday volatility, **TIR (time-in-zone)**, MAGE-style excursion.
- **Layer B — Inter-day / trend** (one value per day/night): HRV, RHR, Recovery, Strain, sleep, temp-baseline.
  → **z-score, EWMA control chart, CUSUM, rolling SD/CV, ACWR** ← the readiness/illness-detection core.

## The indicator stack we adopt (and the ones we reject)
ADOPT: **z-score · EWMA + EWMA control chart · CUSUM · TIR · rolling SD/CV · training-load/ACWR**.
REJECT/DEFER (poor fit for biometrics, redundant with the above):
- **RSI** — momentum oscillator for mean-reverting price; HRV/HR don't oscillate that way → use z-score/percentile.
- **VWAP** — needs "volume"; only valid repurposed as **quality(SQI)-weighted mean** of HRV (do that, don't call it VWAP).
- **GMI** — glucose-A1C specific; N/A without CGM.
- **ATR** — volatility proxy but adds nothing over rolling SD/CV on our data.
- **MAGE** — needs a clear excursion signal (glucose); only a niche fit for daytime HR-reactivity → defer.

## Standard indicator parameters (used everywhere below)
- **z-score:** z = (today − μ_baseline) / σ_baseline. Baseline = personal rolling window (see per-metric). Need ≥7 pts before showing; gray out before.
- **EWMA baseline:** ⭐ HRV readiness = **7-day rolling mean of lnRMSSD, α≈0.25** (Plews 2013 — the athlete standard), this is the PRIMARY signal (today vs last week). **30-day (α=0.0645) = slow context / control-chart baseline only.** Fast(7d)-vs-slow(30d) crossover = readiness shift. (Cited correction: athlete readiness is 7-day, not 30-day.)
- **EWMA control chart (SPC):** λ = 0.2, control limits L = 3·σ·√(λ/(2−λ)). Point outside limits = real signal, not daily noise.
- **CUSUM:** standardized; slack k = 0.5 (detect ≥1σ sustained shift), decision interval h = 5. Two-sided (S+ catches rising RHR/temp, S− catches falling HRV). Reset on alarm.
- **Rolling SD / CV:** window 7 days; CV = SD/mean (HRV-CV is a published readiness marker — Plews).
- **TIR:** % of time inside defined band (zones, sleep-stage targets, recovery color).
- **ACWR (already built):** acute(7d)/chronic(28d) ratio; Gabbett 0.8–1.3 / >1.5. ⚠️ **CONTESTED (Lolli 2019, Impellizzeri 2020–21) — ship as a SOFT TREND only, never a thresholded injury alert. CTL/ATL/TSB (τ42/τ7) is the PRIMARY load model.**

---

# PER-METRIC SPEC

Legend — **Tier:** 🟢 LIVE (iPhone, standard HR 0x180D, no bond, anywhere) · 🔵 FULL (Mac, custom fd4b0001) · ⚪ derived/either.

## 1. Heart Rate (HR)
- **Source/cadence:** 2A37 / k2 / k18, per-second. **Tier:** 🟢 LIVE.
- **Viz:** live line (last 5–10 min) + daily min/avg/max.
- **Indicators:** moving average (30s smooth for display) · intraday **volatility** (rolling SD of HR) for "is this rest or activity" · daily range.
- **Bands:** colored by HR zone (see #16).
- **Tuning:** smoothing window only. No baseline needed (HR is raw input to everything else).

## 2. HRV (RMSSD / lnRMSSD)
- **Source/cadence:** 2A37 RR (intermittent, needs Broadcast-HR) + k20 PPG-HRV fallback; **best = nightly sleep-window value (1/night).** **Tier:** 🟢 live (rough, rest only) / 🔵 FULL (PPG-HRV + sleep-window = the accurate one).
- **Viz:** nightly **line + baseline band** (μ ± 1SD shaded) — the hero trend chart.
- **Indicators (the richest metric):**
  - **EWMA control chart** on lnRMSSD (slow α=0.0645 baseline + λ=0.2 limits) — primary readiness signal.
  - **z-score** badge vs 30-day baseline (today high/low).
  - **CUSUM S−** to catch a slow multi-day HRV decline (overreaching/illness onset).
  - **Rolling 7-day CV** of lnRMSSD — low CV = adapted/stable; rising CV = strain.
  - **Quality-weighted mean** (the honest "VWAP"): weight each RR/PPI by SQI before averaging.
- **Why lnRMSSD:** RMSSD is right-skewed; log makes z-scores/EWMA valid (standard in HRV science).
- **Tuning:** baseline α (30d default), CUSUM k/h, SQI gate threshold, sleep-window selection (last-SWS vs whole-night-clean).

## 3. Resting HR (RHR)
- **Source/cadence:** min of 5-min moving-avg sleeping HR, 1/night. **Tier:** 🔵 FULL (needs sleep window; live can show a provisional resting HR).
- **Viz:** nightly line + control limits.
- **Indicators:** **CUSUM S+** (rising RHR = #1 early illness/overtraining marker — strongest use of CUSUM) · **EWMA baseline** · z-score badge.
- **Bands:** population context (athletic <60, normal 60–100) + personal control limits.
- **Tuning:** CUSUM k/h (sensitivity of the illness alarm), sleeping-window definition.

## 4. Recovery (0–100)
- **Source/cadence:** composite z-score (`0.55·zHRV − 0.20·zRHR − 0.10·zRR + 0.15·zSleep` → 100·Φ(S)), 1/morning. **Tier:** ⚪ (live=provisional from rough HRV; full=accurate after sleep).
- **Viz:** **ring** (today) + nightly **line** (trend).
- **Indicators:** the score IS a z-composite. Add **TIR**: % of last 30 days in green/yellow/red. Optional EWMA of the score for "recovery trend."
- **Bands:** green ≥67 · yellow 34–66 · red <34 (WHOOP-style).
- **Tuning:** the 4 composite weights, baseline length (≥7 nights to show), band cutoffs. Calibrate weights vs WHOOP-app after 7-night unlock.

## 5. Strain / Day Strain (0–21)
- **Source/cadence:** Banister TRIMP → `21·(1−e^(−TRIMP/τ))`, accumulates over the day. **Tier:** ⚪ (computable live from HR+HRmax+zones; full adds backfill).
- **Viz:** **dial** (today, accumulating) + daily **bar** history.
- **Indicators:** **training-load / volume** (TRIMP sum) · **ACWR** (acute7d:chronic28d, Gabbett bands) · 7-day rolling sum.
- **Bands:** ACWR sweet-spot 0.8–1.3 (green), 1.3–1.5 (caution), >1.5 (danger/injury-risk), <0.8 (detraining).
- **Tuning:** **τ** (strain curve steepness) — calibrate by least-squares to ~20–30 real WHOOP Day-Strain values after unlock; 2-anchor fallback. Needs ≥3 days for ACWR (we gate it).

## 6. Stress (Baevsky Stress Index)
- **Source/cadence:** SI = AMo/(2·Mo·MxDMn) from RR histogram, live when RR flows. **Tier:** 🟢 LIVE.
- **Viz:** live gauge + daily line.
- **Indicators:** EWMA smooth (SI is spiky) · z-score vs personal baseline · TIR (% day in high-stress band).
- **Bands:** SI personal — log-scale (rest ~50, stress ~500–1800 in our validation). Use personal percentiles, not absolute cutoffs.
- **Tuning:** EWMA α for smoothing, personal band percentiles.

## 7. Sleep stages (hypnogram)
- **Source/cadence:** Cole-Kripke + HR/HRV/RRV/temp features + HMM smoothing, per-night. **Tier:** 🔵 FULL (needs overnight motion + temp).
- **Viz:** **hypnogram** (stage-vs-time) + **stacked bar** (%per stage) + 7-night trend.
- **Indicators:** **TIR** is the core — % time in Deep/REM/Light/Wake vs AASM targets. Trend EWMA per stage.
- **Bands (AASM adult):** Deep 13–23% · REM 20–25% · Light 45–55% · Wake <10%. Plus our physiology checks (deep front-loaded, REM back-loaded).
- **Tuning:** Cole-Kripke weights, HMM transition matrix, AASM target bands, motion threshold for sleep/wake. Target accuracy = WHOOP's own κ≈0.47.

## 8. Sleep duration / efficiency
- **Source/cadence:** TIB, TST, efficiency = TST/TIB, per-night. **Tier:** 🔵 FULL.
- **Viz:** nightly bars + line.
- **Indicators:** z-score vs personal · TIR (% nights efficiency ≥85%) · 7-night rolling mean · sleep-debt accumulator (CUSUM-style cumulative deficit vs need).
- **Bands:** efficiency ≥85% good · 75–85% fair · <75% poor. Duration vs personal need.
- **Tuning:** sleep-need target, window-detection merge-gap (<10min), efficiency cutoffs.

## 9. Skin temperature
- **Source/cadence:** k18@65 (i16/100), via sync; best = nightly baseline. **Tier:** 🔵 FULL.
- **Viz:** nightly line vs baseline band.
- **Indicators:** **CUSUM S+** (rising temp = fever/illness — pairs with RHR CUSUM for a 2-signal illness flag) · EWMA baseline · z-score.
- **Bands:** personal nightly baseline ± deviation; flag sustained +0.5°C.
- **Tuning:** CUSUM k/h, baseline window (nightly only — daytime temp is confounded by environment).

## 10. Respiratory rate
- **Source/cadence:** derived PPG/RSA live (~9–10/min) + k18 baseline; nightly most stable. **Tier:** 🟢 live(rough) / 🔵 FULL(stable).
- **Viz:** nightly line.
- **Indicators:** EWMA baseline · z-score · CUSUM (elevated resp = illness/respiratory marker, WHOOP uses this).
- **Bands:** personal baseline; sustained +1–2 breaths/min = flag.
- **Tuning:** baseline window; RSA autocorrelation params (flakiest metric — gate to clean sleep).

## 11. SpO₂ (relative trend ONLY)
- **Source/cadence:** k18 RED@61/IR@63 ratio (EWMA-smoothed), uncalibrated. **Tier:** 🔵 FULL.
- **Viz:** relative trend line (explicitly labeled "relative, experimental").
- **Indicators:** EWMA smoothing only; flag relative dips.
- **Bands:** NONE absolute — % is cloud-computed (universal wall). Show trend/dips only.
- **Tuning:** EWMA α. DO NOT present as a clinical %.

## 12. Steps / Motion
- **Source/cadence:** IMU k21 step-count + accel RMS, continuous. **Tier:** 🔵 FULL (strap IMU). (Phone pedometer is a separate optional 🟢 source.)
- **Viz:** daily bar + intraday activity line.
- **Indicators:** daily total (volume) · 7-day rolling mean · TIR (active vs sedentary minutes).
- **Bands:** personal goal.
- **Tuning:** step-detection threshold (validated ~1.5%), active-minute cutoff.

## 13. Calories / Energy
- **Source/cadence:** branched HR+accel (Brage) active + Mifflin BMR, accumulates daily. **Tier:** ⚪ (live from HR; full adds accel branch).
- **Viz:** daily bar (active + BMR stacked).
- **Indicators:** daily total · 7-day mean.
- **Tuning:** BMR inputs (from profile), branched HR/accel blend point, calibrate vs WHOOP after unlock (Keytel ±20–30%).

## 14. VO₂max
- **Source/cadence:** Uth 15.3·HRmax/RHR, updates as HRmax/RHR refine. **Tier:** ⚪.
- **Viz:** single value + slow trend line.
- **Indicators:** EWMA (very slow — fitness changes over weeks) · z vs population norms (age/sex).
- **Bands:** ACSM age/sex percentiles.
- **Tuning:** depends entirely on **measured HRmax** (A3) + accurate RHR — record real HRmax to remove Tanaka ±10bpm error.

## 15. HR Zones (TIR) — the clearest TIR use
- **Source/cadence:** Karvonen HRR zones, minutes accumulate. **Tier:** 🟢 LIVE.
- **Viz:** **stacked bar (minutes per zone per day)** — pure TIR.
- **Indicators:** **TIR** (the metric itself) · weekly zone-distribution.
- **Bands (Karvonen %HRR):** Z1 50–60 · Z2 60–70 · Z3 70–80 · Z4 80–90 · Z5 90–100.
- **Tuning:** HRmax (measured > Tanaka), RHR for HRR. Zone cutoffs.

## 16. Training Load — CTL/ATL/TSB (primary) + ACWR (soft trend)
- **Source/cadence:** daily TRIMP/strain load. **Tier:** ⚪.
- **Viz:** **CTL/ATL/TSB lines (the PMC chart)** primary; ACWR as a secondary soft trend line.
- **Indicators:** **CTL (τ42, fitness) · ATL (τ7, fatigue) · TSB=CTL−ATL (form)** — TrainingPeaks/Banister. ACWR (7:28) optional.
- **Bands:** TSB +fresh / −fatigued / −−overreaching (personal). ACWR 0.8–1.3 shown but ⚠️ NOT a thresholded alert (contested).
- **Tuning:** τ constants (42/7 default, individually tunable 28–49 / 5–10). Needs ≥7 days. ACWR = communication visual only.

---

# Tier summary — what's LIVE on iPhone vs FULL on Mac
- **🟢 LIVE (iPhone, standard HR, anywhere):** HR, rough HRV (rest), Stress (Baevsky), HR zones/TIR, provisional Strain & Recovery, rough Resp.
- **🔵 FULL (Mac, custom service):** accurate sleep-window HRV, PPG-HRV, RHR, skin temp, SpO₂-trend, sleep staging/efficiency, IMU steps, historical backfill, calibrated Strain/Recovery.
- **Merge rule:** iPhone shows live tier instantly; fills full tier from Firebase (Mac-collected) when available; full tier overrides provisional values once the night syncs.

# Build priority for indicators (after H0 core port)
1. **z-score + EWMA baseline** (HRV, RHR, Recovery) — foundation, reused everywhere.
2. **TIR** (HR zones, sleep stages) — easiest, highest clarity.
3. **CUSUM** (RHR + skin temp) — the illness/overtraining early-warning (2-signal flag).
4. **EWMA control chart** (HRV) — the hero readiness chart.
5. **ACWR / load** (already built — port).
6. Rolling SD/CV, quality-weighted HRV mean — polish.
DEFER: RSI, VWAP-as-such, GMI, ATR, MAGE.

# Open tuning items (need data / WHOOP-unlock to finalize)
- Strain τ + calorie blend → calibrate vs WHOOP Day-Strain/kcal after 7-night Health-Monitor unlock.
- Recovery composite weights → head-to-head vs WHOOP-app daily.
- Measured HRmax → record during all-out effort (fixes zones/VO₂max/TRIMP).
- CUSUM k/h sensitivity → tune against a real illness/rest event.
- Baselines need ≥7 nights (gray out before; improve over weeks).
