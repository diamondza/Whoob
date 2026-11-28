package com.tata.whoop.account

import com.tata.whoop.sync.HttpTransport
import java.time.Instant
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WhoopApiTest {
    @Test
    fun readsScoredSleepAcrossPagesAndReportsUnavailableMetrics() = runTest {
        val transport = HttpTransport { method, url, headers, _ ->
            assertEquals("GET", method)
            assertEquals("Bearer fixture", headers["Authorization"])
            when {
                "/activity/sleep?" in url && "nextToken=" !in url -> 200 to """
                    {"records":[{"id":"night","score_state":"SCORED",
                    "score":{"respiratory_rate":15,"stage_summary":{"total_light_sleep_time_milli":10800000,
                    "total_slow_wave_sleep_time_milli":5400000,"total_rem_sleep_time_milli":7200000}}}],
                    "next_token":"a+b"}
                """.trimIndent()
                "/activity/sleep?" in url -> {
                    assertTrue("nextToken=a%2Bb" in url)
                    200 to """{"records":[{"id":"pending","nap":true,"score_state":"PENDING_SCORE",
                        "score":{"respiratory_rate":99}}]}"""
                }
                "/recovery?" in url -> 200 to """{"records":[{"score_state":"SCORED",
                    "score":{"skin_temp_celsius":null,"hrv_rmssd_milli":40}}]}"""
                "/cycle?" in url -> 200 to """{"records":[{"score_state":"SCORED","step_count":7000,
                    "score":{"strain":10}}]}"""
                "/activity/workout?" in url -> 403 to "{}"
                url.endsWith("/user/measurement/body") -> 200 to """{"weight_kilogram":72}"""
                else -> error("Unexpected request")
            }
        }
        val data = WhoopApi(transport).read("fixture", Instant.parse("2026-11-28T12:00:00Z"))
        val sleep = data.sections.single { it.title == "Sleep" }
        assertEquals(listOf("Night sleep", "Nap"), sleep.records.map { it.title })
        assertEquals("15 breaths/min", sleep.records[0].value("Respiratory rate"))
        assertEquals("6 h 30 min", sleep.records[0].value("Time asleep"))
        assertEquals("Unavailable", sleep.records[1].value("Respiratory rate"))
        assertNotNull(sleep.records[1].status)
        val recovery = data.sections.single { it.title == "Recovery" }.records.single()
        assertEquals("Unavailable", recovery.value("Skin temperature"))
        assertEquals("40 ms", recovery.value("HRV (RMSSD)"))
        assertEquals("7000", data.sections.single { it.title == "Daily cycles" }.records.single().value("Steps"))
        assertNotNull(data.sections.single { it.title == "Workouts" }.notice)
        assertEquals("72 kg", data.sections.single { it.title == "Body measurements" }.records.single().value("Weight"))
    }

    @Test
    fun expiredApiTokenPropagatesSoCallerCanRefreshIt() = runTest {
        val transport = HttpTransport { _, _, _, _ -> 401 to "{}" }
        try {
            WhoopApi(transport).read("expired")
            throw AssertionError("Expected 401")
        } catch (error: WhoopHttpException) {
            assertEquals(401, error.status)
        }
    }

    @Test
    fun groupsMeasurementsByWakeDateAndPairsOnlyMatchingCycles() = runTest {
        val transport = HttpTransport { _, url, _, _ ->
            when {
                "/activity/sleep?" in url -> 200 to """
                    {"records":[
                      {"id":"nap","cycle_id":22,"nap":true,"start":"2026-11-28T08:00:00Z",
                       "end":"2026-11-28T09:00:00Z","timezone_offset":"+07:00","score_state":"SCORED",
                       "score":{"respiratory_rate":21}},
                      {"id":"night","cycle_id":22,"start":"2026-11-27T16:00:00Z",
                       "end":"2026-11-28T00:00:00Z","timezone_offset":"+07:00","score_state":"SCORED",
                       "score":{"respiratory_rate":14,"stage_summary":{"total_light_sleep_time_milli":14400000,
                                     "total_slow_wave_sleep_time_milli":7200000,"total_rem_sleep_time_milli":7200000},
                                "sleep_needed":{"baseline_milli":28800000,"need_from_sleep_debt_milli":3600000,
                                   "need_from_recent_strain_milli":0,"need_from_recent_nap_milli":-1800000}}},
                      {"id":"earlier","cycle_id":11,"start":"2026-11-25T16:00:00Z",
                       "end":"2026-11-26T00:00:00Z","timezone_offset":"+07:00","score_state":"SCORED",
                       "score":{"respiratory_rate":13}}
                    ]}
                """.trimIndent()
                "/recovery?" in url -> 200 to """
                    {"records":[
                      {"sleep_id":"night","cycle_id":22,"created_at":"2026-11-28T00:00:00Z",
                       "score_state":"SCORED","score":{"recovery_score":31,"skin_temp_celsius":34.6}},
                      {"sleep_id":"earlier","cycle_id":99,"created_at":"2026-11-27T00:00:00Z",
                       "score_state":"SCORED","score":{"recovery_score":75}}
                    ]}
                """.trimIndent()
                "/cycle?" in url -> 200 to """
                    {"records":[
                      {"id":22,"start":"2026-11-27T16:00:00Z","end":null,"timezone_offset":"+07:00",
                       "score_state":"SCORED","score":{"strain":11.5},"step_count":0},
                      {"id":11,"start":"2026-11-26T01:00:00Z","end":"2026-11-27T15:00:00Z",
                       "timezone_offset":"+07:00","score_state":"SCORED","score":{"strain":12.2}}
                    ]}
                """.trimIndent()
                "/activity/workout?" in url -> 200 to """{"records":[]}"""
                url.endsWith("/user/measurement/body") -> 200 to "{}"
                else -> error("Unexpected request")
            }
        }
        val snapshot = WhoopApi(transport).read("fixture", Instant.parse("2026-11-28T12:00:00Z"))
        val dashboard = WhoopDashboardData(snapshot, java.time.ZoneId.of("Asia/Bangkok"))

        assertEquals("night", dashboard.lastNight?.record?.id)
        assertEquals(30_600_000.0, dashboard.lastNight?.record?.number(WhoopMeasure.SleepNeed))
        assertEquals("22", dashboard.currentCycle?.record?.id)
        assertEquals(0.0, dashboard.currentCycle?.record?.number(WhoopMeasure.Steps))
        assertEquals(34.6, dashboard.latestRecovery?.record?.number(WhoopMeasure.SkinTemperature))
        val breathing = dashboard.series(WhoopMeasure.RespiratoryRate)
        assertEquals(listOf(26, 28), breathing.map { it.date.dayOfMonth })
        assertEquals(listOf(13.0, 14.0), breathing.map { it.value })
        val recovery = dashboard.series(WhoopMeasure.Recovery)
        assertEquals(listOf(26, 28), recovery.map { it.date.dayOfMonth })
        assertEquals(listOf(WhoopStrainRecovery(11.5, 31.0)), dashboard.strainRecovery)
    }

    private fun WhoopRecord.value(label: String) = metrics.single { it.label == label }.value
}
