package com.tata.whoop.core

import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

data class SessionKcal(
    val kcal: Double,
    val method: String,
)

data class AutonomicBalance(
    val ratio: Double,
    val label: String,
)

data class EnergyBalance(
    val expended: Double,
    val intake: Double,
    val weightKg: Double,
) {
    val balance: Double
        get() = intake - expended

    val kgPerWeek: Double
        get() = balance * 7.0 / 7700.0

    val lbPerWeek: Double
        get() = balance * 7.0 / 3500.0

    val status: String
        get() {
            val safeKgPerWeek = weightKg * 0.01
            if (balance <= -250.0) {
                return if (-kgPerWeek > safeKgPerWeek || balance < -1000.0) {
                    "deficit_aggressive"
                } else {
                    "deficit_healthy"
                }
            }
            if (balance >= 250.0) return "surplus"
            return "maintenance"
        }
}

data class FitnessAgeTerm(
    val key: String,
    val inputValue: Double,
    val deltaYears: Double,
    val measured: Boolean,
)

data class FitnessAgeBreakdown(
    val fitnessAge: Double,
    val chronoAge: Double,
    val vo2: Double,
    val vo2BaselineAge: Double,
    val terms: List<FitnessAgeTerm>,
)

object Physiology {
    private const val AccelMetGain = 20.0
    private val hrUnreliableTypes = setOf("Strength", "Yoga")

    fun tanakaHRmax(age: Double): Double = 208.0 - 0.7 * age

    fun karvonenHRR(hr: Double, hrMax: Double, hrRest: Double): Double =
        (hr - hrRest) / (hrMax - hrRest)

    fun karvonenZone(hr: Double, hrMax: Double, hrRest: Double): Int {
        val r = karvonenHRR(hr = hr, hrMax = hrMax, hrRest = hrRest)
        if (r < 0.5) return 0
        if (r >= 1.0) return 4
        return ((r - 0.5) / 0.1).toInt() + 1
    }

    fun banisterTRIMP(dtMin: Double, hrr: Double, male: Boolean): Double {
        val x = max(0.0, min(1.0, hrr))
        val factor = if (male) 0.64 * exp(1.92 * x) else 0.86 * exp(1.67 * x)
        return max(0.0, dtMin) * x * factor
    }

    fun uthVO2max(hrMax: Double, hrRest: Double): Double = 15.3 * hrMax / hrRest

    fun kcalPerMin(hr: Double, weightKg: Double, age: Double, male: Boolean = true): Double {
        val v = if (male) {
            -55.0969 + 0.6309 * hr + 0.1988 * weightKg + 0.2017 * age
        } else {
            -20.4022 + 0.4472 * hr - 0.1263 * weightKg + 0.0740 * age
        }
        return max(0.0, v / 4.184)
    }

    fun mifflinBMR(weightKg: Double, heightCm: Double, age: Double, male: Boolean): Double =
        10.0 * weightKg + 6.25 * heightCm - 5.0 * age + if (male) 5.0 else -161.0

    fun katchMcArdleBMR(weightKg: Double, bodyFatPct: Double): Double {
        val lbm = weightKg * (1.0 - bodyFatPct / 100.0)
        return 370.0 + 21.6 * lbm
    }

    fun epocKcal(strain: Double, activeKcal: Double): Double {
        val frac = min(0.15, max(0.03, 0.03 + strain / 21.0 * 0.12))
        return max(0.0, activeKcal * frac)
    }

    fun branchedKcalPerMin(
        hr: Double,
        accelG: Double?,
        weightKg: Double,
        heightCm: Double,
        age: Double,
        male: Boolean,
        hrMax: Double,
        hrRest: Double,
    ): Double {
        val rmr = mifflinBMR(weightKg = weightKg, heightCm = heightCm, age = age, male = male) / 1440.0
        val hrEE = max(rmr, kcalPerMin(hr = hr, weightKg = weightKg, age = age, male = male))
        val accEE = if (accelG != null) {
            val mets = min(10.0, max(0.0, AccelMetGain * accelG))
            rmr * (1.0 + mets)
        } else {
            hrEE
        }
        val hrr = max(0.0, min(1.0, (hr - hrRest) / (hrMax - hrRest)))
        val w = max(0.0, min(1.0, (hrr - 0.30) / (0.50 - 0.30)))
        return w * hrEE + (1.0 - w) * accEE
    }

    fun metForActivity(type: String): Double =
        when (type) {
            "Run" -> 9.0
            "Bike" -> 7.0
            "Walk" -> 3.5
            "Strength" -> 5.0
            "HIIT" -> 8.0
            "Cardio" -> 7.0
            "Yoga" -> 2.5
            "Swim" -> 8.0
            else -> 6.0
        }

    fun metKcal(type: String, weightKg: Double, minutes: Double): Double =
        metForActivity(type) * 3.5 * weightKg / 200.0 * max(0.0, minutes)

    fun reconcileSessionKcal(
        hrKcal: Double,
        type: String,
        weightKg: Double,
        minutes: Double,
        avgHRR: Double,
    ): SessionKcal {
        if (hrUnreliableTypes.contains(type)) {
            return SessionKcal(kcal = metKcal(type = type, weightKg = weightKg, minutes = minutes), method = "MET")
        }
        if (avgHRR >= 0.30) return SessionKcal(kcal = hrKcal, method = "HR")
        return SessionKcal(kcal = metKcal(type = type, weightKg = weightKg, minutes = minutes), method = "MET")
    }

    fun stepsKcal(steps: Int, weightKg: Double, heightCm: Double): Double {
        val strideM = heightCm / 100.0 * 0.414
        val km = max(0, steps).toDouble() * strideM / 1000.0
        return km * weightKg * 0.74
    }

    fun recoveryHours(strain: Double, recovery: Double): Double {
        val factor = 1.3 - recovery / 100.0 * 0.8
        return min(72.0, round(max(0.0, strain) * 2.2 * factor))
    }

    fun trainingEffect(strain: Double): String =
        if (strain >= 18.0) {
            "Overreaching"
        } else if (strain >= 14.0) {
            "Highly improving"
        } else if (strain >= 10.0) {
            "Improving"
        } else if (strain >= 5.0) {
            "Maintaining"
        } else {
            "Minor"
        }

    fun strainBand(s: Double): String =
        if (s >= 18.0) {
            "All-out"
        } else if (s >= 14.0) {
            "High"
        } else if (s >= 10.0) {
            "Moderate"
        } else {
            "Light"
        }

    fun trainingEffectAerobic(zoneMin: List<Double>): Double {
        if (zoneMin.size < 5) return 0.0
        val load = zoneMin[1] + 2.0 * zoneMin[2] + 3.0 * zoneMin[3] + zoneMin[4]
        return min(5.0, load / 30.0)
    }

    fun trainingEffectAnaerobic(zoneMin: List<Double>): Double {
        if (zoneMin.size < 5) return 0.0
        val load = zoneMin[3] + 3.0 * zoneMin[4]
        return min(5.0, load / 8.0)
    }

    fun autonomicBalance(sd1: Double, sd2: Double): AutonomicBalance {
        if (sd2 <= 0.0) return AutonomicBalance(ratio = 0.0, label = "-")
        val r = sd1 / sd2
        return AutonomicBalance(
            ratio = r,
            label = if (r >= 0.5) {
                "Parasympathetic (recovery)"
            } else if (r >= 0.3) {
                "Balanced"
            } else {
                "Sympathetic (stress)"
            },
        )
    }

    fun fitnessAge(
        vo2max: Double,
        rhr: Double?,
        bodyFatPct: Double?,
        smi: Double? = null,
        age: Double,
        male: Boolean,
    ): Double = fitnessAgeBreakdown(
        vo2max = vo2max,
        rhr = rhr,
        bodyFatPct = bodyFatPct,
        smi = smi,
        measured = false,
        age = age,
        male = male,
    ).fitnessAge

    fun fitnessAgeBreakdown(
        vo2max: Double,
        rhr: Double?,
        bodyFatPct: Double?,
        smi: Double? = null,
        measured: Boolean = false,
        age: Double,
        male: Boolean,
    ): FitnessAgeBreakdown {
        val base = if (male) 38.0 else 33.0
        val slope = if (male) 0.325 else 0.30
        val vo2BaselineAge = 20.0 + (base - vo2max) / slope
        var fa = vo2BaselineAge
        val terms = mutableListOf<FitnessAgeTerm>()

        if (rhr != null) {
            val d = (rhr - 60.0) * 0.08
            fa += d
            terms += FitnessAgeTerm(key = "rhr", inputValue = rhr, deltaYears = d, measured = true)
        }
        if (bodyFatPct != null) {
            val d = (bodyFatPct - if (male) 18.0 else 25.0) * 0.15
            fa += d
            terms += FitnessAgeTerm(key = "fat", inputValue = bodyFatPct, deltaYears = d, measured = measured)
        }
        if (smi != null) {
            val ref = if (male) 8.5 else 6.5
            val d = (ref - smi) * 1.5
            fa += d
            terms += FitnessAgeTerm(key = "muscle", inputValue = smi, deltaYears = d, measured = measured)
        }

        return FitnessAgeBreakdown(
            fitnessAge = min(85.0, max(18.0, fa)),
            chronoAge = age,
            vo2 = vo2max,
            vo2BaselineAge = vo2BaselineAge,
            terms = terms,
        )
    }
}
