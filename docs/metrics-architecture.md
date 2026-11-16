# METRICS — Layered Architecture (data pipeline) — WhoopLocal

Decided 2026-06-08. The full metric pipeline: from raw sensor bytes → base metrics → statistical transforms →
composite scores → alerts → calibration. Defines WHICH metrics we can actually compute from our decoded
WHOOP 5.0 signals, what needs external input, and where each lives. Pairs with [`metrics-spec.md`](metrics-spec.md)
(indicator params per metric).

## Data-availability legend
- ✅ **strap** — derivable from signals we've already decoded (HR/RR/accel/gyro/PPG-RED-IR/k18-temp/k18-records).
- 🟡 **manual / optional-BLE** — needs user input or an extra BLE peripheral (smart scale). Not from the strap.
- ❌ **external sensor** — needs hardware the strap lacks (CGM glucose, bioimpedance body-fat). Out of scope unless added.
- SpO₂ = 🔶 relative-trend only (absolute % is cloud-computed — universal wall).
## Tier legend (from hybrid app): 🟢 LIVE iPhone (standard HR, anywhere) · 🔵 FULL Mac (custom svc) · ⚪ either.

---

# LAYER 0 — Raw signals (sensor streams)
What the hardware physically emits. Not shown to user; the input to Layer 1.
- Instantaneous HR (2A37 / k2 type40 @8 / k18 @14) — ✅ 🟢
- RR-intervals (2A37, when Broadcast-HR on) — ✅ 🟢
- PPG raw RED@61 / IR@63, 25 Hz (k20) — ✅ 🔵
- Tri-axial accel + gyro (k21 IMU, 100 Hz) — ✅ 🔵
- Skin temperature raw (k18 @65, i16/100) — ✅ 🔵
- k18 1-Hz history records (HR/temp/resp-baseline/ts) — ✅ 🔵
- (external) glucose stream / body-composition / scale weight — ❌🟡

# LAYER 1 — Base metrics (cleaned measurements per window)
One clean value per measurement window. The "facts."
| Metric | Avail | Tier | Source / window |
|---|---|---|---|
| Heart rate | ✅ | 🟢 | per-second, smoothed |
| Resting HR (RHR) | ✅ | 🔵 | min of 5-min moving-avg sleeping HR, 1/night |
| HRV — RMSSD / lnRMSSD | ✅ | 🟢/🔵 | RR or PPG-PPI, sleep-window median |
| HRV — SDNN | ✅ | 🔵 | sleep-window |
| Respiratory rate | ✅ | 🟢/🔵 | PPG/RSA live + nightly baseline |
| Skin-temp deviation | ✅ | 🔵 | nightly baseline − tonight |
| SpO₂ trend (relative) | 🔶 | 🔵 | RED/IR ratio, uncalibrated |
| Steps / cadence | ✅ | 🔵 | IMU step-count |
| Activity / motion intensity | ✅ | 🔵 | accel RMS → MET proxy |
| Time-in-HR-zone (min) | ✅ | 🟢 | Karvonen HRR bins |
| Energy expenditure (kcal) | ✅ | ⚪ | branched HR+accel + BMR |
| Sleep window (TIB/TST/onset/wake) | ✅ | 🔵 | motion+HR window detect |
| Sleep stages (Deep/REM/Light/Wake min) | ✅ | 🔵 | staging classifier |
| Sleep disturbances / awakenings | ✅ | 🔵 | wake bouts in window |
| Body weight | 🟡 | ⚪ | manual / BLE scale |
| Body fat % / lean mass | ❌ | — | bioimpedance scale only |
| Glucose | ❌ | — | CGM only |

# LAYER 2 — Transforms / indicators (statistical operators on Layer-1 series)
Turns a raw series into something interpretable vs the person's own history.
(params locked in [`metrics-spec.md`](metrics-spec.md))
- **z-score** — vs personal rolling baseline (≥7 pts). Every Layer-1 trend metric.
- **EWMA baseline** — slow α=0.0645 (~30d) + fast α=0.25 (~7d); crossover = readiness shift. HRV/RHR/temp/resp.
- **EWMA control chart** — λ=0.2, L=3σ√(λ/(2−λ)). HRV (hero readiness chart), RHR.
- **CUSUM** — k=0.5σ, h=5σ, two-sided. RHR-S+ & temp-S+ (illness), HRV-S− (overreaching).
- **Rolling SD / CV** — 7-day; HRV-CV = readiness marker (Plews).
- **TIR (time-in-range)** — HR zones, sleep-stage %, recovery-color days.
- **lnRMSSD** — log-transform HRV before any z/EWMA (skew fix).
- **Quality-weighted mean** — weight HRV/PPI by SQI (the honest "VWAP").
- **Training-load EWMAs** — feed Layer-3 CTL/ATL.

# LAYER 3 — Composite scores (combine metrics+transforms into one number)
The "headline" numbers. Each is transparent (we know its inputs/weights).
| Score | Range | Inputs | Notes |
|---|---|---|---|
| **Recovery** | 0–100 | z(HRV).55 − z(RHR).20 − z(RR).10 + z(Sleep).15 → 100·Φ | autonomic readiness this morning (WHOOP-style) |
| **Sleep Score** | 0–100 | duration/need · efficiency · stage-balance · disturbances · timing | Oura/WHOOP-style; define weights |
| **Strain / Day Strain** | 0–21 | Banister TRIMP → 21·(1−e^(−TRIMP/τ)) | cardiovascular load, log-mapped |
| **Stress (intraday)** | index | Baevsky SI from RR histogram | EWMA-smoothed, personal percentiles |
| **CTL (Fitness)** | load | EWMA τ=42d of daily TRIMP | chronic load (TrainingPeaks PMC) |
| **ATL (Fatigue)** | load | EWMA τ=7d of daily TRIMP | acute load |
| **TSB (Form/Freshness)** | ± | CTL_yesterday − ATL_yesterday | +fresh/tapered, −fatigued, −−overreaching |
| **ACWR** | ratio | acute7d / chronic28d load | injury-risk lens; sweet 0.8–1.3 |
| **Readiness** | 0–100 | Recovery + Sleep + TSB-balance + temp/illness-penalty | the TOP composite (broader than Recovery) |
| **VO₂max** | ml/kg/min | Uth 15.3·HRmax/RHR | fitness estimate |
| **Sleep Regularity Index** | 0–100 | bed/wake-time consistency (7d) | circadian stability (good addition) |
| **Sleep debt** | h | cumulative (need − TST) | CUSUM-style accumulator |

Note — **two training-load lenses, keep both:** CTL/ATL/TSB = *fitness-fatigue-form* (performance/taper lens);
ACWR = *acute:chronic ratio* (injury-risk lens). Same TRIMP input, different question.
Recovery vs Readiness — **Recovery** = narrow autonomic (HRV/RHR this morning); **Readiness** = wide
(recovery + sleep + training balance/TSB + illness flag). Readiness is the "should I push today" headline.

# LAYER 4 — Alerts & insights (rules on Layer-2/3 signals)
Actionable. Each fires from a defined condition; explainable.
- **Illness early-warning (2-signal):** CUSUM-S+ on RHR **and** skin-temp both breach → "possible illness, 1–2d early." Add resp-rate-up as a 3rd confirmation.
- **Overreaching:** HRV CUSUM-S− sustained + TSB very negative + ACWR >1.5 → "back off."
- **Optimal training window:** Recovery green + TSB ≥ 0 → "good day to push."
- **Detraining:** ACWR <0.8 for N days → "load dropping."
- **Sleep-debt:** cumulative debt > threshold → "prioritize sleep."
- **Circadian drift:** SRI falling → "irregular sleep timing."
- **Strain-vs-recovery mismatch:** high strain on low recovery repeatedly → "chronic under-recovery."
- **Data-quality:** SQI low / sensor gap → "metric uncertain today" (don't show false precision).

# LAYER 5 — Calibration & personalization (makes the above trustworthy)
- **Personal baselines:** rolling EWMA per metric; everything is relative-to-you, not population.
- **Measured HRmax** (record all-out effort) → corrects zones / VO₂max / TRIMP (removes Tanaka ±10bpm).
- **τ (strain) + kcal blend** → least-squares to real WHOOP Day-Strain/kcal after 7-night unlock.
- **Recovery/Readiness weights** → head-to-head vs WHOOP-app; tune.
- **CUSUM k/h** → tune vs a real illness/rest event (avoid false alarms).
- **Validation refs:** Polar H10 (HRV gold), fingertip oximeter (SpO₂), counted steps (done ~1.5%).
- **Warm-up gates:** baselines need ≥7 nights (gray out before; sharpen over weeks).

---

# What to BUILD vs PARK (honesty)
- **BUILD (all ✅ from strap):** HR, RHR, HRV(RMSSD/SDNN/lnRMSSD), Resp, Skin-temp-dev, Steps/activity, zones/TIR, kcal, sleep window/stages/disturbances → and every Layer-3 score except those needing externals → Recovery, Sleep Score, Strain, Stress, CTL/ATL/TSB, ACWR, Readiness, VO₂max, SRI, sleep-debt → all Layer-4 alerts.
- **OPTIONAL integrations:** 🟡 weight via BLE scale (was P10) or manual → feeds BMR/kcal. ❌ glucose via CGM, ❌ body-fat via bioimpedance — design hooks but defer (separate sensors).
- **TREND-ONLY:** 🔶 SpO₂ relative (never an absolute %).
