# SPEC — How the system tells asleep from awake (sleep/wake detection)

Cited explanation (2026-06-09) of how we decide WHEN you fell asleep / woke up, what signals distinguish
sleep from wake, exactly how OUR code does it, its limits, and research-backed improvements. Pairs with
`SleepStaging.swift` and [`data-reliability.md`](data-reliability.md).

## 1. The signals that separate sleep from wake (what bodies do)
| Signal | Awake | Asleep | Used by us? |
|---|---|---|---|
| **Movement** (accelerometer) | frequent | still / few micro-movements | ✅ PRIMARY (Cole-Kripke) |
| **Heart rate** | higher, variable | drops ~near nightly minimum, stable | 🔶 staging only, not the wake gate |
| **HRV** | lower | rises (parasympathetic "rest & digest") | 🔶 staging only |
| **Respiratory rate** | variable | slower, more regular | 🔶 staging only |
| **Skin temperature** | — | rises at sleep onset | 🔶 staging only |
Movement alone gets you most of the way (you're still when asleep, move when awake) — that's **actigraphy**,
the 40-year clinical standard. HR/HRV/temp make onset/offset sharper and enable stage scoring.

## 2. How OUR system does it (exactly, from `SleepStaging.stage`)
1. **Epoching** — the live buffer is 1 `SleepSample`/minute (motion = max |accel|−1g that minute, + HR/HRV/
   resp/temp). Resampled to **60-s epochs**.
2. **Cole-Kripke sleep/wake** — the clinical actigraphy algorithm: a **weighted sum of activity over a 7-epoch
   window** (4 before, current, 2 after; weights `[106,54,58,76,230,74,67]`), scaled by `0.0001`; **< 1 → asleep,
   ≥ 1 → awake**. We **self-calibrate** the activity scale to the person/night (90th-percentile of the night's
   motion → ~20 counts) so it adapts to how "busy" your accelerometer runs.
3. **Main sleep period** — take the **longest run of asleep epochs, merging wake gaps < 10 min**. Its start =
   **sleep onset**, its end = **wake time**. (This is the van Hees-style "sustained inactivity → sleep period"
   idea: find the big block, ignore brief stirs.)
4. **Wake within sleep** — an epoch inside the window is re-marked Wake if Cole-Kripke says wake, OR motion >
   60% of the night's high, OR HR is missing.
5. **Auto-detect "you woke up"** (`maybeFinalizeNight`) — once ≥ 6 h is buffered AND recent motion spikes
   (last-15-min average > 3× the night's median, min 0.05 g) → treat as wake-up → finalize. (Manual "Finalize
   night" does the same on demand.)
6. (Then HR/HRV/RRV/temp features split the asleep epochs into Deep/REM/Light — a separate step from sleep/wake.)

## 3. Cited basis
- **Cole-Kripke (1992)** — the most-used actigraphy sleep/wake algorithm: linear weighted sum of activity counts
  over a 7-minute window, score < 1 = sleep. We port it directly. [40-yr actigraphy review, npj Digital Medicine]
- **Actigraphy = clinical standard** for at-home sleep estimation (movement → sleep/wake). [npj Digit Med 2023]
- **Consumer wearables add HR/PPG** to motion → better wake detection + staging than motion alone. [Walch/Olivia
  2020 SLEEP; "Detecting sleep using HR + motion vs PSG"]
- **van Hees** — estimate the sleep period from the accelerometer alone (sustained-inactivity window), no diary. [Sci Reports 2022]

## 4. Limits (honest)
- **Motion-only sleep/wake over-counts sleep.** If you lie still awake (reading, insomnia, meditation), Cole-
  Kripke calls it sleep → onset too early, TST too high. This is actigraphy's well-known weakness.
- **HR/HRV/temp don't yet gate sleep/wake** (only staging) — so we miss the HR-drop cue that marks true onset.
- **Self-calibration assumes a real sleep block exists** in the buffer; a fragmented night or short buffer skews it.
- **Wear + data gaps** → mis-scoring; needs ≥120 HR samples to run at all.
- **No nap / multi-sleep handling** — we take one main block per finalize.

## 5. Research-backed improvements (proposed)
1. **Fuse HR into the wake gate (not just staging).** Mark an epoch awake when motion is low BUT HR is well
   above the night's sleeping minimum → catches "still but awake". Cuts actigraphy's sleep over-count.
2. **HR-drop onset detector.** Sleep onset ≈ first sustained drop of HR toward the nightly trough + motion
   cessation — sharper and earlier-correct than motion alone.
3. **HRV/temp confirmation.** Onset confirmed when HRV rises + skin-temp rises; wake when they reverse.
4. **Circadian/time-of-day prior.** Weight the main-sleep search toward the user's usual bedtime window
   (we already capture onset/wake for SRI) → disambiguates naps from the main sleep.
5. **Personalize the Cole-Kripke threshold** per user over multiple nights.
6. **Validate vs a sleep diary / PSG night** to quantify onset/offset error (target actigraphy-class agreement).

## 6. Bottom line
We decide asleep-vs-awake with **Cole-Kripke actigraphy on per-minute movement**, pick the **longest still block**
as the sleep period (onset → wake), and auto-trigger at a **morning movement spike**. It's the clinical-standard
method and works well, but movement-only over-counts "lying still awake"; the highest-value upgrade is to **fold
heart-rate (and HRV/temp) into the sleep/wake decision**, which is what better consumer wearables do.

## Sources
- 40 years of actigraphy + Cole-Kripke (state of the art): https://www.nature.com/articles/s41746-023-00802-1 · https://pmc.ncbi.nlm.nih.gov/articles/PMC10039037/
- Cole-Kripke algorithm detail (7-min window, /100, clip 300, <1=sleep): https://oslerinhealth.org/help/actigraph.sleepr/reference/apply_cole_kripke.html
- Detecting sleep using HR + motion vs actigraphy/PSG (Walch 2020): https://academic.oup.com/sleep/article/43/7/zsaa045/5811697
- Detecting sleep outside the clinic with wearable HR (van Hees-style): https://www.nature.com/articles/s41598-022-11792-7
- Wearables in sleep research — state of the science: https://academic.oup.com/sleep/article/47/4/zsad325/7501518
