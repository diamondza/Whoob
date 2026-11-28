package com.tata.whoop

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.tata.whoop.account.WhoopAccountUi
import com.tata.whoop.account.WhoopMetric
import com.tata.whoop.account.WhoopRecord as WhoopAccountRecord
import com.tata.whoop.account.WhoopSection
import java.util.Locale

private const val DemoEnergy = 68
private const val DemoStress = 1.4f
private const val DemoStressLabel = "Balanced"
private const val DemoSteps = "6,480"
private const val Unavailable = "Unavailable"

@Composable
internal fun MonitorScreen(
    metrics: DashboardMetrics,
    connectionStatus: String,
    connected: Boolean,
    demo: Boolean,
    onDemoToggle: () -> Unit,
    onConnect: () -> Unit,
    onStop: () -> Unit,
    onOpenDiagnostics: () -> Unit,
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(18.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item { HealthScreenHeader("Monitor", demo, onDemoToggle) }
        item {
            DashboardCard {
                val status = when (connectionStatus) {
                    "idle", "disconnected" -> "Strap disconnected"
                    "streaming" -> "Streaming"
                    else -> connectionStatus.replaceFirstChar(Char::uppercase)
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(9.dp).background(
                            if (demo || connected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            CircleShape,
                        ),
                    )
                    Text(
                        text = if (demo) "Moving" else status,
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.weight(1f),
                    )
                    if (demo) {
                        Text(
                            "$DemoSteps steps",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyMedium,
                            textAlign = TextAlign.End,
                        )
                    }
                }
                if (!demo) {
                    metrics.strapBattery?.let {
                        Text("Battery $it%", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    val connecting = connectionStatus == "scanning" || connectionStatus == "connecting" ||
                        connectionStatus == "reconnecting..."
                    if (connected || connecting) {
                        OutlinedButton(onClick = onStop) { Text("Stop") }
                    } else {
                        Button(onClick = onConnect) { Text("Connect / Scan") }
                    }
                    OutlinedButton(onClick = onOpenDiagnostics) { Text("Diagnostics") }
                }
            }
        }
        item { MonitorMeters(metrics, demo) }
        item {
            DashboardCard {
                Text(
                    "Cardio Age",
                    modifier = Modifier.semantics { heading() },
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.primary,
                )
                Text(
                    text = if (demo) "34 years" else Unavailable,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Bold,
                )
                if (demo) Text("Heart and lung fitness", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (demo) {
            item {
                DashboardCard {
                    OutlinedButton(onClick = onOpenDiagnostics) { Text("Diagnostics") }
                }
            }
        }
    }
}

@Composable
private fun MonitorMeters(metrics: DashboardMetrics, demo: Boolean) {
    val meters: @Composable (Modifier) -> Unit = { modifier ->
        MonitorMeter(
            label = if (demo) "Stress" else "Stress index",
            value = if (demo) DemoStressLabel else metrics.stressIndex?.toString(),
            detail = if (demo) "$DemoStress out of 3" else null,
            progress = if (demo) DemoStress / 3f else null,
            tint = MaterialTheme.colorScheme.tertiary,
            modifier = modifier,
        )
        MonitorMeter(
            label = "Energy",
            value = if (demo) "$DemoEnergy%" else null,
            detail = if (demo) "Body battery" else null,
            progress = if (demo) DemoEnergy / 100f else null,
            tint = MaterialTheme.colorScheme.secondary,
            modifier = modifier,
        )
    }
    if (LocalDensity.current.fontScale >= 1.5f) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) { meters(Modifier.fillMaxWidth()) }
    } else {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { meters(Modifier.weight(1f)) }
    }
}

@Composable
private fun MonitorMeter(
    label: String,
    value: String?,
    detail: String?,
    progress: Float?,
    tint: Color,
    modifier: Modifier,
) {
    val displayedValue = value ?: Unavailable
    DashboardCard(
        modifier = modifier.clearAndSetSemantics {
            contentDescription = listOfNotNull(label, displayedValue, detail).joinToString(", ")
        },
    ) {
        Text(label, color = tint, style = MaterialTheme.typography.titleMedium)
        Text(displayedValue, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.headlineSmall)
        progress?.let {
            LinearProgressIndicator(
                progress = { it },
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp).height(7.dp),
                color = tint,
                trackColor = MaterialTheme.colorScheme.outline,
            )
        }
        detail?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
}

@Composable
internal fun VitalsScreen(
    metrics: DashboardMetrics,
    whoopAccount: WhoopAccountUi,
    strapModel: String?,
    onWhoopConnect: () -> Unit,
    onWhoopRefresh: () -> Unit,
    onWhoopDisconnect: () -> Unit,
    demo: Boolean,
    connected: Boolean,
    onDemoToggle: () -> Unit,
    onOpenMonitor: () -> Unit,
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(18.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item { HealthScreenHeader("Vitals", demo, onDemoToggle) }
        item {
            WhoopConnectionCard(
                account = whoopAccount,
                strapModel = strapModel,
                demo = demo,
                onConnect = onWhoopConnect,
                onRefresh = onWhoopRefresh,
                onDisconnect = onWhoopDisconnect,
            )
        }
        if (!demo && !connected) {
            item {
                DashboardCard {
                    Text("Connect a strap to see heart rate and HRV.")
                    Button(onClick = onOpenMonitor) { Text("Open Monitor") }
                }
            }
        }
        item {
            MetricGroup(
                "Heart",
                MetricReading("Heart Rate", metrics.heartRate?.let { "$it bpm" }),
                MetricReading("Resting HR", metrics.restingHeartRate?.let { "$it bpm" }),
                MetricReading("HRV (RMSSD)", metrics.hrv?.let { it.asMilliseconds() }),
                MetricReading("SDNN", metrics.sdnn?.let { it.asMilliseconds() }),
                if (demo) {
                    MetricReading("Stress", "$DemoStress / 3")
                } else {
                    MetricReading("Stress index", metrics.stressIndex?.toString())
                },
            )
        }
        val whoopSections = if (demo) sampleWhoopSections else whoopAccount.snapshot?.sections.orEmpty()
        whoopSections.forEach { section ->
            item(key = "whoop-" + section.title) { WhoopSectionCard(section) }
        }
        if (demo) {
            item {
                MetricGroup(
                    "Fitness",
                    MetricReading("VO₂max", "52.3 mL/kg/min"),
                    MetricReading("Fitness (CTL)", "9.8"),
                    MetricReading("Fatigue (ATL)", "12.1"),
                    MetricReading("Form (TSB)", "−2.3"),
                )
            }
            item {
                MetricGroup(
                    "Activity",
                    MetricReading("Day Strain", metrics.strain?.let { String.format(Locale.getDefault(), "%.1f", it) }),
                    MetricReading("Steps", DemoSteps),
                    MetricReading("Calories", "1,820 kcal"),
                )
            }
        }
        if (!demo && whoopAccount.snapshot == null) item { SleepCard(metrics.sleep) }
    }
}

@Composable
private fun WhoopConnectionCard(
    account: WhoopAccountUi,
    strapModel: String?,
    demo: Boolean,
    onConnect: () -> Unit,
    onRefresh: () -> Unit,
    onDisconnect: () -> Unit,
) {
    DashboardCard {
        Text(
            if (demo) "WHOOP account · Sample data" else "WHOOP account",
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() },
        )
        if (demo) return@DashboardCard

        Text(
            when {
                account.connected -> "WHOOP records from the last 7 days"
                account.awaitingConsent -> "Finish allowing access in your browser."
                account.configured -> "Connect to sync sleep, recovery and activity from WHOOP."
                else -> "WHOOP account connection is unavailable in this build."
            },
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        strapModel?.let { Text("Bluetooth strap: $it", style = MaterialTheme.typography.bodySmall) }
        account.message?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (account.busy) {
            Text("Connecting to WHOOP…", style = MaterialTheme.typography.bodySmall)
        } else if (account.connected) {
            Button(onClick = onRefresh) { Text("Refresh WHOOP data") }
            OutlinedButton(onClick = onDisconnect) { Text("Disconnect WHOOP account") }
        } else if (account.configured) {
            Button(onClick = onConnect) {
                Text(if (account.awaitingConsent) "Restart WHOOP sign-in" else "Connect WHOOP account")
            }
        }
    }
}

@Composable
private fun WhoopSectionCard(section: WhoopSection) {
    var recordLimit by rememberSaveable(section.title) { mutableIntStateOf(1) }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(
            section.title,
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.semantics { heading() },
        )
        section.notice?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        if (section.records.isEmpty() && section.notice == null) {
            Text("No WHOOP records in the last 7 days.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        section.records.take(recordLimit).forEach { record ->
            DashboardCard {
                Text(record.title, fontWeight = FontWeight.SemiBold)
                record.period?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                record.status?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                if (record.metrics.isEmpty() && record.status == null) {
                    Text("No measurements available.")
                }
                record.metrics.forEach { metric ->
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline)
                    Row(
                        modifier = Modifier.fillMaxWidth()
                            .clearAndSetSemantics { contentDescription = "${metric.label}, ${metric.value}" },
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(metric.label, modifier = Modifier.weight(1f))
                        Text(
                            metric.value,
                            modifier = Modifier.weight(1f),
                            fontWeight = FontWeight.SemiBold,
                            textAlign = TextAlign.End,
                        )
                    }
                }
            }
        }
        if (section.records.size > recordLimit) {
            OutlinedButton(onClick = { recordLimit += 3 }) { Text("Show more ${section.title.lowercase()}") }
        }
    }
}

private val sampleWhoopSections = listOf(
    WhoopSection("Sleep", listOf(WhoopAccountRecord("Night sleep", null, listOf(
        WhoopMetric("Respiratory rate", "14.2 breaths/min"),
        WhoopMetric("Time asleep", "7 h 24 min"),
        WhoopMetric("Light sleep", "3 h 54 min"),
        WhoopMetric("Deep sleep", "1 h 28 min"),
        WhoopMetric("REM sleep", "2 h 2 min"),
    ), null))),
    WhoopSection("Recovery", listOf(WhoopAccountRecord("Recovery", null, listOf(
        WhoopMetric("Skin temperature", "33.4 °C"),
        WhoopMetric("Recovery score", "76%"),
        WhoopMetric("Blood oxygen", "97%"),
    ), null))),
    WhoopSection("Daily cycles", listOf(WhoopAccountRecord("Physiological cycle", null, listOf(
        WhoopMetric("Day strain", "9.8"),
        WhoopMetric("Steps", "7842"),
    ), null))),
    WhoopSection("Workouts", listOf(WhoopAccountRecord("Running", null, listOf(
        WhoopMetric("Workout strain", "7.9"),
        WhoopMetric("Distance", "4250 m"),
    ), null))),
    WhoopSection("Body measurements", listOf(WhoopAccountRecord("WHOOP profile", null, listOf(
        WhoopMetric("Height", "1.75 m"),
        WhoopMetric("Weight", "71 kg"),
    ), null))),
)

@Composable
internal fun HealthScreenHeader(title: String, demo: Boolean, onDemoToggle: () -> Unit) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                text = title,
                modifier = Modifier.semantics { heading() },
                style = MaterialTheme.typography.headlineMedium,
                fontWeight = FontWeight.Bold,
            )
            if (demo) {
                Text(
                    "Sample readings",
                    color = MaterialTheme.colorScheme.primary,
                    style = MaterialTheme.typography.labelLarge,
                )
            }
        }
        DemoDataChip(demo, onDemoToggle)
    }
}

private data class MetricReading(val label: String, val value: String?)

@Composable
private fun MetricGroup(title: String, vararg readings: MetricReading) {
    val largeText = LocalDensity.current.fontScale >= 1.5f
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = title,
            modifier = Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.primary,
        )
        DashboardCard {
            readings.forEachIndexed { index, reading ->
                if (index > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outline)
                val value = reading.value ?: Unavailable
                val modifier = Modifier
                    .fillMaxWidth()
                    .clearAndSetSemantics { contentDescription = "${reading.label}, $value" }
                    .padding(vertical = 7.dp)
                val valueColor = if (reading.value == null) {
                    MaterialTheme.colorScheme.onSurfaceVariant
                } else {
                    MaterialTheme.colorScheme.onSurface
                }
                if (largeText) {
                    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(reading.label)
                        Text(value, color = valueColor, fontWeight = FontWeight.SemiBold)
                    }
                } else {
                    Row(
                        modifier = modifier,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(reading.label, modifier = Modifier.weight(1f))
                        Text(
                            value,
                            modifier = Modifier.weight(1f),
                            color = valueColor,
                            textAlign = TextAlign.End,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
    }
}

private fun Double.asMilliseconds(): String = String.format(Locale.getDefault(), "%.0f ms", this)
