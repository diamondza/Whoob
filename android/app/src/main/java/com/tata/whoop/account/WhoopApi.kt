package com.tata.whoop.account

import com.tata.whoop.sync.HttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import org.json.JSONObject
import java.net.URLEncoder
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import kotlin.math.abs

internal data class WhoopMetric(val label: String, val value: String, val number: Double? = null)

internal data class WhoopRecord(
    val title: String,
    val period: String?,
    val metrics: List<WhoopMetric>,
    val status: String?,
    val start: OffsetDateTime? = null,
    val end: OffsetDateTime? = null,
    val id: String? = null,
    val cycleId: String? = null,
    val sleepId: String? = null,
    val nap: Boolean = false,
)

internal data class WhoopSection(
    val title: String,
    val records: List<WhoopRecord> = emptyList(),
    val notice: String? = null,
)

internal data class WhoopSnapshot(val sections: List<WhoopSection>, val retrievedAt: Instant)

internal class WhoopHttpException(val status: Int) : Exception()

internal class WhoopApi(
    private val http: HttpTransport,
    private val base: String = "https://api.prod.whoop.com/developer/v2",
) {
    suspend fun read(accessToken: String, now: Instant = Instant.now()): WhoopSnapshot = coroutineScope {
        val start = now.minus(7, ChronoUnit.DAYS)
        val headers = mapOf("Authorization" to "Bearer $accessToken", "Accept" to "application/json")
        val endpoints = listOf(
            Triple("Sleep", "/activity/sleep", ::sleep),
            Triple("Recovery", "/recovery", ::recovery),
            Triple("Daily cycles", "/cycle", ::cycle),
            Triple("Workouts", "/activity/workout", ::workout),
        )
        val collections = endpoints.map { (title, path, decode) ->
            async {
                section(title) {
                    val (records, partial) = collection(path, headers, start, now, decode)
                    WhoopSection(title, records, if (partial) "Showing the first records available." else null)
                }
            }
        }
        val body = async {
            section("Body measurements") {
                WhoopSection("Body measurements", listOf(measurements(get("/user/measurement/body", headers))))
            }
        }
        WhoopSnapshot(collections.map { it.await() } + body.await(), now)
    }

    suspend fun revoke(accessToken: String) {
        val (status, _) = http.send(
            "DELETE", "$base/user/access", mapOf("Authorization" to "Bearer $accessToken"), null,
        )
        if (status != 204) throw WhoopHttpException(status)
    }

    private suspend fun section(title: String, fetch: suspend () -> WhoopSection): WhoopSection {
        return try {
            fetch()
        } catch (error: CancellationException) {
            throw error
        } catch (error: WhoopHttpException) {
            if (error.status == 401) throw error
            val message = when (error.status) {
                403 -> "Permission unavailable. Reconnect WHOOP to review access."
                404 -> "No data available."
                429 -> "WHOOP request limit reached. Try again later."
                else -> "Could not load this section. Refresh to retry."
            }
            WhoopSection(title, notice = message)
        } catch (_: Exception) {
            WhoopSection(title, notice = "Could not load this section. Refresh to retry.")
        }
    }

    private suspend fun collection(
        path: String,
        headers: Map<String, String>,
        start: Instant,
        end: Instant,
        decode: (JSONObject) -> WhoopRecord,
    ): Pair<List<WhoopRecord>, Boolean> {
        val results = mutableListOf<WhoopRecord>()
        val seen = mutableSetOf<String>()
        var next: String? = null
        repeat(8) {
            val query = "?limit=25&start=${encode(start.toString())}&end=${encode(end.toString())}" +
                (next?.let { "&nextToken=${encode(it)}" } ?: "")
            val json = get("$path$query", headers)
            val records = json.getJSONArray("records")
            for (index in 0 until records.length()) results.add(decode(records.getJSONObject(index)))
            next = json.string("next_token")
            if (next == null) return results to false
            if (!seen.add(requireNotNull(next))) return results to true
        }
        return results to true
    }

    private suspend fun get(path: String, headers: Map<String, String>): JSONObject {
        val (status, body) = http.send("GET", "$base$path", headers, null)
        if (status != 200) throw WhoopHttpException(status)
        return JSONObject(body)
    }
}

private fun sleep(record: JSONObject): WhoopRecord {
    val score = record.scored()
    val stage = score?.optJSONObject("stage_summary")
    val need = score?.optJSONObject("sleep_needed")
    val sleepStages = listOf(
        WhoopMeasure.LightSleep.label to "total_light_sleep_time_milli",
        WhoopMeasure.DeepSleep.label to "total_slow_wave_sleep_time_milli",
        WhoopMeasure.RemSleep.label to "total_rem_sleep_time_milli",
    )
    val measuredStages = sleepStages.mapNotNull { (_, field) -> stage?.number(field) }
    val metrics = buildList {
        add(metric(WhoopMeasure.RespiratoryRate.label, score?.number("respiratory_rate"), " breaths/min"))
        if (measuredStages.size == sleepStages.size) {
            add(durationMetric(WhoopMeasure.TimeAsleep.label, measuredStages.sum()))
        }
        sleepStages.forEach { (label, field) -> stage?.number(field)?.let { add(durationMetric(label, it)) } }
        listOf(
            "Time in bed" to "total_in_bed_time_milli",
            "Awake" to "total_awake_time_milli",
            "Missing data" to "total_no_data_time_milli",
        ).forEach { (label, field) -> stage?.number(field)?.let { add(durationMetric(label, it)) } }
        stage?.number("sleep_cycle_count")?.let { add(metric("Sleep cycles", it, digits = 0)) }
        stage?.number("disturbance_count")?.let { add(metric("Disturbances", it, digits = 0)) }
        addAll(score.metrics(
            "Sleep performance" to Field("sleep_performance_percentage", "%"),
            "Sleep efficiency" to Field("sleep_efficiency_percentage", "%"),
            "Sleep consistency" to Field("sleep_consistency_percentage", "%"),
        ))
        val sleepNeeds = listOf(
            "Baseline sleep need" to "baseline_milli",
            "Sleep debt adjustment" to "need_from_sleep_debt_milli",
            "Strain adjustment" to "need_from_recent_strain_milli",
            "Nap adjustment" to "need_from_recent_nap_milli",
        )
        val total = sleepNeeds.mapNotNull { (_, field) -> need?.number(field) }
        if (total.size == sleepNeeds.size && total.sum() > 0) {
            add(durationMetric(WhoopMeasure.SleepNeed.label, total.sum()))
        }
        sleepNeeds.forEach { (label, field) -> need?.number(field)?.let { add(durationMetric(label, it)) } }
    }
    return WhoopRecord(
        if (record.optBoolean("nap")) "Nap" else "Night sleep",
        record.period(), metrics, record.scoringStatus(),
        start = record.moment("start"),
        end = record.moment("end"),
        id = record.identifier("id"),
        cycleId = record.identifier("cycle_id"),
        nap = record.optBoolean("nap"),
    )
}

private fun recovery(record: JSONObject): WhoopRecord {
    val score = record.scored()
    val metrics = listOf(metric(WhoopMeasure.SkinTemperature.label, score?.number("skin_temp_celsius"), " °C", 2)) +
        score.metrics(
            WhoopMeasure.Recovery.label to Field("recovery_score", "%"),
            WhoopMeasure.RestingHeartRate.label to Field("resting_heart_rate", " bpm"),
            WhoopMeasure.Hrv.label to Field("hrv_rmssd_milli", " ms"),
            WhoopMeasure.BloodOxygen.label to Field("spo2_percentage", "%"),
        )
    return WhoopRecord(
        "Recovery", record.timestamp("created_at"), metrics,
        if (score?.optBoolean("user_calibrating") == true) "WHOOP is calibrating." else record.scoringStatus(),
        start = record.moment("created_at"),
        cycleId = record.identifier("cycle_id"),
        sleepId = record.identifier("sleep_id"),
    )
}

private fun cycle(record: JSONObject): WhoopRecord {
    val metrics = record.scored().metrics(
        WhoopMeasure.Strain.label to Field("strain"),
        "Average heart rate" to Field("average_heart_rate", " bpm"),
        "Max heart rate" to Field("max_heart_rate", " bpm"),
        WhoopMeasure.Energy.label to Field("kilojoule", " kJ"),
    ) + listOfNotNull(record.number("step_count")?.let { metric(WhoopMeasure.Steps.label, it, digits = 0) })
    return WhoopRecord(
        "Physiological cycle", record.period(), metrics, record.scoringStatus(),
        start = record.moment("start"),
        end = record.moment("end"),
        id = record.identifier("id"),
    )
}

private fun workout(record: JSONObject): WhoopRecord {
    val score = record.scored()
    val metrics = score.metrics(
        "Workout strain" to Field("strain"),
        "Average heart rate" to Field("average_heart_rate", " bpm"),
        "Max heart rate" to Field("max_heart_rate", " bpm"),
        WhoopMeasure.Energy.label to Field("kilojoule", " kJ"),
        "Distance" to Field("distance_meter", " m"),
        "Elevation gain" to Field("altitude_gain_meter", " m"),
        "Elevation change" to Field("altitude_change_meter", " m"),
        "Recorded" to Field("percent_recorded", "%"),
    )
    val zones = score?.optJSONObject("zone_durations")
    val zoneNames = listOf("zero", "one", "two", "three", "four", "five")
    val zonesMetrics = zoneNames.mapIndexedNotNull { index, name ->
        zones?.number("zone_${name}_milli")?.let { durationMetric("Heart rate zone $index", it) }
    }
    return WhoopRecord(
        record.string("sport_name") ?: "Workout", record.period(), metrics + zonesMetrics, record.scoringStatus(),
        start = record.moment("start"),
        end = record.moment("end"),
    )
}

private fun measurements(record: JSONObject): WhoopRecord = WhoopRecord(
    "WHOOP profile", null,
    record.metrics(
        "Height" to Field("height_meter", " m", 2),
        "Weight" to Field("weight_kilogram", " kg"),
        "Max heart rate" to Field("max_heart_rate", " bpm"),
    ), null,
)

private data class Field(val key: String, val unit: String = "", val digits: Int = 1)

private fun JSONObject?.metrics(vararg fields: Pair<String, Field>): List<WhoopMetric> =
    fields.mapNotNull { (label, field) ->
        this?.number(field.key)?.let { metric(label, it, field.unit, field.digits) }
    }

private fun metric(label: String, value: Double?, unit: String = "", digits: Int = 1): WhoopMetric =
    WhoopMetric(label, value?.let {
        val places = if (it % 1.0 == 0.0) 0 else digits
        String.format(Locale.getDefault(), "%.${places}f", it) + unit
    } ?: "Unavailable", value)

private fun durationMetric(label: String, millis: Double): WhoopMetric {
    val minutes = (abs(millis) / 60_000L).toLong()
    val sign = if (millis < 0) "−" else ""
    return WhoopMetric(label, "$sign${minutes / 60} h ${minutes % 60} min", millis)
}

private fun JSONObject.scored(): JSONObject? =
    optJSONObject("score").takeIf { string("score_state") == "SCORED" }

private fun JSONObject.scoringStatus(): String? = when (string("score_state")) {
    "PENDING_SCORE" -> "WHOOP is still calculating this record."
    "UNSCORABLE" -> "WHOOP could not score this record."
    else -> null
}

private fun JSONObject.period(): String? {
    val start = timestamp("start") ?: return null
    return timestamp("end")?.let { "$start – $it" } ?: start
}

private fun JSONObject.timestamp(field: String): String? =
    moment(field)?.format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.SHORT))

private fun JSONObject.moment(field: String): OffsetDateTime? =
    string(field)?.let { timestamp ->
        runCatching {
            val instant = Instant.parse(timestamp)
            val offset = string("timezone_offset")?.let { runCatching { ZoneOffset.of(it) }.getOrNull() }
                ?: java.time.ZoneId.systemDefault().rules.getOffset(instant)
            OffsetDateTime.ofInstant(instant, offset)
        }.getOrNull()
    }

private fun JSONObject.identifier(field: String): String? = when (val value = opt(field)) {
    is Number -> value.toString()
    is String -> value.takeIf(String::isNotBlank)
    else -> null
}

private fun JSONObject.number(key: String): Double? =
    optDouble(key, Double.NaN).takeIf(Double::isFinite)

internal fun JSONObject.string(key: String): String? =
    (opt(key) as? String)?.takeIf(String::isNotBlank)

private fun encode(value: String) = URLEncoder.encode(value, Charsets.UTF_8.name())
