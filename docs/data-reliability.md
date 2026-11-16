# SPEC — Data Reliability, the danger of one-dimensional analysis, and how to harden it

Honest, cited assessment (2026-06-08) of how trustworthy our personally-computed values are (calories, strain/
hard-effort, metabolism, steps, recovery, sleep deep/light/REM), what goes wrong when raw data is analyzed
one-dimensionally, and the concrete CONDITIONS we should add to the analysis. Sources are official / peer-
reviewed / world-class-org. The in-app MethodSheet states per-metric accuracy.

## 1. How reliable is each value? (confidence tiers, cited)
Tiers: 🟢 trustworthy (absolute) · 🟡 trend-only / directional · 🔴 weak (relative/experimental).

| Value | Tier | Why (cited) |
|---|---|---|
| **Heart rate** (rest/steady) | 🟢 | Stanford: wrist PPG HR within ~2–5% of ECG (Apple 2.0%); **worse during fast motion**. |
| **Nocturnal RHR** | 🟢 | Dial 2025: CCC 0.91, MAPE ~3% vs ECG (sleep window). |
| **Nocturnal HRV (RMSSD)** | 🟡→🟢 | Best devices CCC 0.94/MAPE 8.2%; **PPG-HRV < ECG, esp. HF**; very sensitive to motion/contact/light. Ours is 🟡 until the sleep-window PPG-HRV is wired. |
| **Metabolism (BMR)** | 🟡 | Mifflin-St Jeor ≈ ±10% at population level; an estimate, not measured. |
| **Calories (active/total)** | 🔴 | **Stanford: NO wrist device within acceptable error** — walk/run ~27–31%, **cycling 52%**, range **27–93%**; worse for higher BMI, darker skin, males. HR→kcal is fundamentally weak. |
| **Strain / hard-effort** (TRIMP) | 🟡 | Sound model, but **τ uncalibrated** + inherits HRmax error → good *relatively*, not an absolute truth. |
| **Steps** | 🟢→🟡 | Validated ~1.5% walking on good pedometers; **ours is crude** (one accel sample/frame) and under-counts arm-still activity (cycling, carrying). |
| **Recovery (composite)** | 🟡 | Only as good as its inputs (HRV/RHR/sleep) + needs ≥7 nights + **hand-set weights**; consumer HRV has only *small–moderate* association with clinical outcomes. |
| **Sleep duration / efficiency** | 🟡 | Accel+HR staging ~60–70% epoch agreement vs PSG. |
| **Sleep stages (Deep/Light/REM)** | 🔴→🟡 | **Systematic bias: REM under-estimated, Deep over-estimated** across consumer devices; commercial κ 0.21–0.53 (ours targets ~0.47). **Our extra risk:** we *rank-allocate to typical AASM proportions*, so stage % can look "normal by construction" and hide real deviation. |
| **SpO₂** | 🔴 | Relative trend only; true clinical % is not computed here. |

**Bottom line:** HR/RHR are solid; HRV/strain/recovery/sleep-duration are **directionally** useful (trends, not absolutes); **calories and sleep-stage breakdown are the weakest** and must be framed as estimates.

## 2. The danger of one-dimensional / raw-data analysis
Looking at one signal, one day, at face value, fails in specific ways:
1. **Confounders masquerade as physiology.** HRV/RHR move with caffeine, alcohol, posture, late meals, room
   temperature, stress, illness, *and* sensor artifact — a low HRV reading may be a watch that shifted on the
   wrist, not the body. Acting on the raw number treats noise as signal.
2. **Single-signal false alarms.** A one-off RHR bump or a single bad-contact HRV night looks like "illness/
   overreaching" if read alone → **alert fatigue**, then users ignore the real alerts.
3. **Regression to the mean.** An extreme day is usually followed by a normal one regardless of any action —
   so "I did X and it improved" is often just statistics, not causation. One-day cause→effect claims mislead.
4. **False precision / false confidence.** Showing "1,820 kcal" or "Deep 1 h 38 m" implies a certainty the
   ±27–93% (kcal) / REM-under-Deep-over (stages) error doesn't support. A confident number invites bad decisions.
5. **Demographic bias.** Stanford found error rises with BMI, skin tone and sex — a one-size formula is less
   right for some users than others.
6. **Garbage-in.** Cold-start (no baseline), low signal quality, naps, or a non-worn strap all produce numbers
   that *look* valid. Without a quality gate, they're analyzed as if real.
7. **Construct artifacts.** Forcing sleep stages to AASM proportions, or a fixed 8 h sleep-need, bakes the
   "answer" into the method — the output can't reveal what the method assumed away.

## 3. How to develop these values now (cited best-practice → our actions)
**A. Quality-gate every reading (SQI + baseline + wear).** Don't show/flag a value when signal quality is low,
the strap wasn't worn, or the baseline has <7 nights. Apple Vitals & Garmin HRV-Status both require ~7 nights
before scoring. → add an SQI/coverage gate + "warming up (n/7)" everywhere (we have it for Recovery; extend).

**B. Never alert on one signal — require corroboration.** Apple Vitals flags only when **≥2 overnight metrics**
leave the typical range; we already do a 2-signal illness flag (RHR+temp). → make *every* health alert need ≥2
agreeing signals and/or ≥2–3 day persistence (CUSUM), never a single day.

**C. Attach confidence, not just a value.** Show a confidence level / ± band, and label estimates as estimates
(esp. calories, sleep stages). Fitbit/Garmin show a "personal range"; we show accuracy in the ⓘ sheet — surface
it on the value too (e.g. "≈1,800 kcal, ±25%").

**D. Analyze trends, not single days; isolate confounders.** Use the 7-day baseline + EWMA + CUSUM (we have)
as the *primary* read, not the daily number. Use the Journal to **adjust for confounders** (Cohen's d already
controls with-vs-without) and to **exclude** alcohol/illness/travel nights from the baseline. Avoid one-day
cause→effect claims (regression-to-mean).

**E. Personalize + calibrate to ground truth.** Drive everything from the Profile (done: age/sex/weight/height/
activity) and calibrate the weak models: strain **τ** and **calorie** model against real WHOOP/▒ values; **measure
HRmax** (removes ±10 bpm → fixes zones/VO₂max/strain/kcal); validate HRV/RHR vs a Polar H10/ECG (target CCC>0.9).

**F. Fix the known biases.** Sleep: stop *forcing* AASM proportions — let the features speak, then **correct the
REM-under / Deep-over tendency**; flag low-confidence nights. Calories: keep BMR floor + accel-branching (done)
and present as a range. Steps: improve the detector (full accel array) for arm-still activities.

**G. Be honest in copy.** "directionally right, not yet trued"; "estimate"; "trend matters more than the number."
This is a trust feature, not a disclaimer — it's what separates us from black-box scores.

## 4. Concrete CONDITIONS to add to the analysis (proposed, buildable)
1. **Confidence field on every SummaryCard** — high / medium / estimate, from: baseline maturity (n≥7), signal
   quality, and the metric's known error tier (table above). Calories & sleep-stages default to "estimate".
2. **Coverage / wear gate** — if the night/day wasn't sufficiently sampled, show "low coverage — interpret with
   care" instead of a confident verdict.
3. **2-signal + persistence rule for any watch/warn** — already for illness; apply to under-recovery, rising
   RHR, elevated resp (≥2 of {RHR↑, temp↑, resp↑, HRV↓} and/or CUSUM-sustained), never one day.
4. **Confounder-aware baseline** — exclude journal-tagged alcohol/illness/travel nights from the rolling
   baseline; annotate readings that have a same-day confounder tag.
5. **Range display for weak metrics** — kcal shown as ±25%; sleep stages shown with a "±" / low-confidence badge;
   never a false-precise single number for 🔴-tier values.
6. **No single-day causation** — Journal Impacts already use ≥N logs + pooled SD; keep the ≥-data gate and label
   it "association, not proof".
7. **Demographic caveat** — note that calorie/EE error is higher for some bodies; lean on relative change.

## Sources
- Stanford wrist-wearable HR & energy-expenditure accuracy (HR ~2–5%; EE 27–93%, none acceptable; bias by BMI/skin/sex): https://med.stanford.edu/news/all-news/2017/05/fitness-trackers-accurately-measure-heart-rate-but-not-calories-burned.html · https://pmc.ncbi.nlm.nih.gov/articles/PMC5491979/
- 6-device wearable sleep-stage vs PSG (REM under / Deep over; κ range): https://academic.oup.com/sleepadvances/article/6/2/zpaf021/8090472
- 11-device multicenter sleep-tracker validation (macro-F1 0.26–0.69): https://pmc.ncbi.nlm.nih.gov/articles/PMC10654909/
- Nocturnal RHR/HRV validation in consumer wearables (CCC 0.91/0.94): https://pmc.ncbi.nlm.nih.gov/articles/PMC12367097/
- Consumer wearable resting-HRV health associations (small–moderate) + confounders: https://pmc.ncbi.nlm.nih.gov/articles/PMC12693838/
- Apple Watch Vitals — ≥2-out-of-typical-range flag, 7-night baseline: https://support.apple.com/guide/watch/vitals-apd15aa7ed96/watchos
- National Sleep Foundation sleep-duration recommendations: https://pubmed.ncbi.nlm.nih.gov/29073412/
