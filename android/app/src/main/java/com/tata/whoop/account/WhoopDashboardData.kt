package com.tata.whoop.account

import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

internal enum class WhoopMeasure(val label: String) {
    Recovery("Recovery score"),
    Strain("Day strain"),
    Steps("Steps"),
    Energy("Energy"),
    RestingHeartRate("Resting heart rate"),
    Hrv("HRV (RMSSD)"),
    SkinTemperature("Skin temperature"),
    BloodOxygen("Blood oxygen"),
    RespiratoryRate("Respiratory rate"),
    TimeAsleep("Time asleep"),
    SleepNeed("Total sleep need"),
    LightSleep("Light sleep"),
    DeepSleep("Deep sleep"),
    RemSleep("REM sleep"),
}

internal fun WhoopRecord.number(measure: WhoopMeasure): Double? =
    metrics.firstOrNull { it.label == measure.label }?.number

internal data class DatedWhoopRecord(val date: LocalDate, val record: WhoopRecord)

internal data class WhoopPoint(val date: LocalDate, val value: Double)

internal data class WhoopStrainRecovery(val strain: Double, val recovery: Double)

internal class WhoopDashboardData(snapshot: WhoopSnapshot, zone: ZoneId = ZoneId.systemDefault()) {
    val today: LocalDate = snapshot.retrievedAt.atZone(zone).toLocalDate()
    val firstDay: LocalDate = today.minusDays(6)
    private val sleep = snapshot.records("Sleep").filterNot(WhoopRecord::nap)
    private val recovery = snapshot.records("Recovery")
    private val cycles = snapshot.records("Daily cycles")
    private val sleepById = sleep.mapNotNull { record -> record.id?.let { it to record } }.toMap()

    val lastNight: DatedWhoopRecord? = sleep.mapNotNull { record ->
        record.end?.takeUnless { it.toInstant().isAfter(snapshot.retrievedAt) }?.let {
            DatedWhoopRecord(it.toLocalDate(), record)
        }
    }.maxWithOrNull(compareBy { it.record.end })
    private val datedRecovery = recovery.mapNotNull { record ->
        val date = sleepById[record.sleepId]?.end?.toLocalDate() ?: record.start?.toLocalDate()
        date?.let { DatedWhoopRecord(it, record) }
    }
    val latestRecovery: DatedWhoopRecord? = datedRecovery
        .filter { it.date <= today }
        .maxWithOrNull(compareBy({ it.date }, { it.record.start }))
    val currentCycle: DatedWhoopRecord? = cycles.mapNotNull { record ->
        val started = record.start ?: return@mapNotNull null
        val date = started.toLocalDate()
        if (started.toInstant() <= snapshot.retrievedAt && date in firstDay..today &&
            (record.end == null || date == today)
        ) DatedWhoopRecord(date, record) else null
    }.maxWithOrNull(compareBy({ it.record.end == null }, { it.record.start }))
    val activities: List<WhoopRecord> = snapshot.records("Workouts").filter {
        it.start?.toLocalDate() == today
    }

    private val datedCycles = cycles.mapNotNull { record ->
        record.start?.toLocalDate()?.let { DatedWhoopRecord(it, record) }
    }
    private val datedSleep = sleep.mapNotNull { record ->
        record.end?.toLocalDate()?.let { DatedWhoopRecord(it, record) }
    }

    private val datesByMeasure = mapOf(
        WhoopMeasure.Recovery to datedRecovery,
        WhoopMeasure.Hrv to datedRecovery,
        WhoopMeasure.RestingHeartRate to datedRecovery,
        WhoopMeasure.SkinTemperature to datedRecovery,
        WhoopMeasure.BloodOxygen to datedRecovery,
        WhoopMeasure.Strain to datedCycles,
        WhoopMeasure.Steps to datedCycles,
        WhoopMeasure.TimeAsleep to datedSleep,
        WhoopMeasure.RespiratoryRate to datedSleep,
    )

    fun series(measure: WhoopMeasure): List<WhoopPoint> =
        datesByMeasure[measure].orEmpty().filter { it.date in firstDay..today }
            .sortedWith(compareBy({ it.date }, { it.record.end ?: it.record.start }))
            .mapNotNull { entry -> entry.record.number(measure)?.let { WhoopPoint(entry.date, it) } }
            .associateBy(WhoopPoint::date).values.toList()

    val strainRecovery: List<WhoopStrainRecovery> = run {
        val strainById = cycles.mapNotNull { record ->
            val id = record.id ?: return@mapNotNull null
            record.number(WhoopMeasure.Strain)?.let { id to it }
        }.toMap()
        datedRecovery.filter { it.date in firstDay..today }
            .mapNotNull { entry ->
                val id = entry.record.cycleId ?: return@mapNotNull null
                val strain = strainById[id] ?: return@mapNotNull null
                val score = entry.record.number(WhoopMeasure.Recovery) ?: return@mapNotNull null
                id to WhoopStrainRecovery(strain, score)
            }.distinctBy { it.first }.map { it.second }
    }
}

private fun WhoopSnapshot.records(title: String): List<WhoopRecord> =
    sections.firstOrNull { it.title == title }?.records.orEmpty()

internal fun LocalDate.whoopDate(): String = format(DateTimeFormatter.ofPattern("MMM d"))
