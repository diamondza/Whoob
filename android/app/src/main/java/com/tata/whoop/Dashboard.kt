package com.tata.whoop

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.Home
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarDefaults
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.tata.whoop.account.WhoopAccountUi
import com.tata.whoop.account.WhoopDashboardData
import com.tata.whoop.account.WhoopMeasure
import com.tata.whoop.account.number
import com.tata.whoop.account.whoopDate
import com.tata.whoop.ble.WhoopBle
import java.text.NumberFormat
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToInt

private val CanvasTop = Color(0xFF182729)
private val CanvasBottom = Color(0xFF101A1C)
private val CardColor = Color(0xFF222E30)
private val Outline = Color(0xFF3A4A4B)
private val Muted = Color(0xFFB0BDBE)
private val Mint = Color(0xFF80E0D7)
private val Green = Color(0xFF44D976)
internal val ChartBlue = Color(0xFF6AA7FF)
private val Gold = Color(0xFFFFD070)
private val LowRecovery = Color(0xFFF67C83)
private val DashboardMaxWidth = 600.dp

private val DashboardColors = darkColorScheme(
    primary = Mint,
    secondary = Green,
    tertiary = Gold,
    onPrimary = CanvasBottom,
    secondaryContainer = Color(0xFF375556),
    onSecondaryContainer = Mint,
    surface = CardColor,
    onSurface = Color(0xFFF4F8F8),
    onSurfaceVariant = Muted,
    outline = Outline,
)

private enum class DashboardTab {
    Today, Monitor, Vitals, Trends, Coach,
}

internal data class SleepSummary(
    val minutes: Int,
    val goalMinutes: Int? = null,
    val date: LocalDate? = null,
    val stages: List<Pair<String, Int>> = emptyList(),
)

internal data class DashboardMetrics(
    val recovery: Int? = null,
    val strain: Double? = null,
    val strainTarget: Int? = null,
    val readiness: Int? = null,
    val sleep: SleepSummary? = null,
    val heartRate: Int? = null,
    val hrv: Double? = null,
    val sdnn: Double? = null,
    val stressIndex: Int? = null,
    val restingHeartRate: Int? = null,
    val strapBattery: Int? = null,
)

private val DemoMetrics = DashboardMetrics(
    recovery = SampleHistory.last().recovery,
    strain = SampleHistory.last().strain,
    strainTarget = 15,
    readiness = 72,
    sleep = SleepSummary(minutes = SampleHistory.last().sleepMinutes, goalMinutes = 480),
    heartRate = 72,
    hrv = SampleHistory.last().hrv.toDouble(),
    sdnn = 74.0,
    restingHeartRate = 53,
    strapBattery = 78,
)

@Composable
internal fun GenieMaxApp(
    onConnect: () -> Unit,
    onStop: () -> Unit,
    whoopAccount: WhoopAccountUi,
    whoopCallback: Int,
    onWhoopConnect: () -> Unit,
    onWhoopRefresh: () -> Unit,
    onWhoopDisconnect: () -> Unit,
    diagnosticsContent: @Composable (onBack: () -> Unit) -> Unit,
) {
    var tab by rememberSaveable { mutableStateOf(DashboardTab.Today) }
    var demo by rememberSaveable { mutableStateOf(false) }
    var diagnosticsOpen by rememberSaveable { mutableStateOf(false) }
    var coachQuestion by rememberSaveable { mutableStateOf<CoachQuestion?>(null) }
    val toggleDemo = {
        demo = !demo
        coachQuestion = null
    }
    val selectTab: (DashboardTab) -> Unit = { destination ->
        tab = destination
        diagnosticsOpen = false
    }
    LaunchedEffect(whoopCallback) {
        if (whoopCallback > 0) selectTab(DashboardTab.Vitals)
    }
    LaunchedEffect(whoopAccount.connected, tab, demo) {
        if (whoopAccount.connected && !demo && whoopAccount.snapshot == null && !whoopAccount.busy &&
            tab in listOf(DashboardTab.Today, DashboardTab.Vitals, DashboardTab.Trends)
        ) {
            onWhoopRefresh()
        }
    }
    val whoopHistory = remember(whoopAccount.snapshot) {
        whoopAccount.snapshot?.let { WhoopDashboardData(it) }
    }
    val screenState = rememberSaveableStateHolder()
    val live by WhoopBle.state.collectAsStateWithLifecycle()
    val metrics = if (demo) {
        DemoMetrics
    } else if (live.connected) {
        DashboardMetrics(
            heartRate = live.hr,
            hrv = live.rmssd,
            sdnn = live.sdnn,
            stressIndex = live.stressSI,
            strapBattery = live.battery,
        )
    } else {
        DashboardMetrics()
    }

    BackHandler(enabled = tab != DashboardTab.Today) {
        if (diagnosticsOpen) {
            diagnosticsOpen = false
        } else {
            tab = DashboardTab.Today
        }
    }

    MaterialTheme(colorScheme = DashboardColors) {
        Scaffold(
            modifier = Modifier
                .fillMaxSize()
                .background(Brush.verticalGradient(listOf(CanvasTop, CanvasBottom))),
            containerColor = Color.Transparent,
            contentColor = MaterialTheme.colorScheme.onSurface,
            contentWindowInsets = WindowInsets.safeDrawing,
            bottomBar = {
                DashboardNavigation(tab, selectTab)
            },
        ) { insets ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(insets)
                    .consumeWindowInsets(insets),
                contentAlignment = Alignment.TopCenter,
            ) {
                Box(Modifier.widthIn(max = DashboardMaxWidth).fillMaxSize()) {
                    val screenKey = if (diagnosticsOpen) "Diagnostics" else tab.name
                    screenState.SaveableStateProvider(screenKey) {
                        when (tab) {
                            DashboardTab.Today -> TodayDashboard(
                                metrics = metrics,
                                account = whoopAccount,
                                history = whoopHistory.takeUnless { demo },
                                onWhoopRefresh = onWhoopRefresh,
                                onOpenVitals = { selectTab(DashboardTab.Vitals) },
                                demo = demo,
                                connected = live.connected,
                                onDemoToggle = toggleDemo,
                                onOpenMonitor = { tab = DashboardTab.Monitor },
                            )
                            DashboardTab.Monitor -> if (diagnosticsOpen) {
                                diagnosticsContent { diagnosticsOpen = false }
                            } else {
                                MonitorScreen(
                                    metrics = metrics,
                                    connectionStatus = live.status,
                                    connected = live.connected,
                                    demo = demo,
                                    onDemoToggle = toggleDemo,
                                    onConnect = onConnect,
                                    onStop = onStop,
                                    onOpenDiagnostics = { diagnosticsOpen = true },
                                )
                            }
                            DashboardTab.Vitals -> VitalsScreen(
                                metrics = metrics,
                                whoopAccount = whoopAccount,
                                strapModel = live.model.takeIf { live.connected },
                                onWhoopConnect = onWhoopConnect,
                                onWhoopRefresh = onWhoopRefresh,
                                onWhoopDisconnect = onWhoopDisconnect,
                                demo = demo,
                                connected = live.connected,
                                onDemoToggle = toggleDemo,
                                onOpenMonitor = { tab = DashboardTab.Monitor },
                            )
                            DashboardTab.Trends -> TrendsScreen(
                                account = whoopAccount,
                                history = whoopHistory,
                                onWhoopRefresh = onWhoopRefresh,
                                onOpenVitals = { selectTab(DashboardTab.Vitals) },
                                demo = demo,
                                onDemoToggle = toggleDemo,
                                onAskCoach = { question ->
                                    coachQuestion = question
                                    tab = DashboardTab.Coach
                                },
                            )
                            DashboardTab.Coach -> CoachScreen(
                                demo = demo,
                                metrics = metrics,
                                question = coachQuestion,
                                onDemoToggle = toggleDemo,
                                onChooseQuestion = { coachQuestion = it },
                                onCloseQuestion = { coachQuestion = null },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DashboardNavigation(tab: DashboardTab, onSelect: (DashboardTab) -> Unit) {
    if (LocalDensity.current.fontScale >= 1.5f && LocalConfiguration.current.screenWidthDp < 500) {
        Surface(color = CanvasBottom) {
            Column(
                Modifier.windowInsetsPadding(NavigationBarDefaults.windowInsets)
                    .padding(horizontal = 4.dp),
            ) {
                for (destinations in DashboardTab.entries.chunked(3)) {
                    Row(Modifier.fillMaxWidth()) {
                        for (destination in destinations) {
                            val current = destination == tab
                            TextButton(
                                onClick = { onSelect(destination) },
                                modifier = Modifier.weight(1f).semantics { selected = current },
                                contentPadding = PaddingValues(horizontal = 4.dp, vertical = 8.dp),
                            ) {
                                Text(
                                    destination.name,
                                    color = if (current) Mint else Muted,
                                    fontWeight = if (current) FontWeight.Bold else FontWeight.Normal,
                                )
                            }
                        }
                    }
                }
            }
        }
        return
    }
    NavigationBar(containerColor = CanvasBottom) {
        DashboardTab.entries.forEach { destination ->
            NavigationBarItem(
                selected = tab == destination,
                onClick = { onSelect(destination) },
                icon = {
                    when (destination) {
                        DashboardTab.Today -> Icon(Icons.Filled.Home, contentDescription = null)
                        DashboardTab.Monitor -> Icon(
                            painterResource(R.drawable.ic_monitor),
                            contentDescription = null,
                        )
                        DashboardTab.Vitals -> Icon(Icons.Filled.Favorite, contentDescription = null)
                        DashboardTab.Trends -> Icon(
                            painterResource(R.drawable.ic_trends),
                            contentDescription = null,
                        )
                        DashboardTab.Coach -> Icon(
                            painterResource(R.drawable.ic_coach),
                            contentDescription = null,
                        )
                    }
                },
                label = { Text(destination.name) },
            )
        }
    }
}

@Composable
private fun TodayDashboard(
    metrics: DashboardMetrics,
    account: WhoopAccountUi,
    history: WhoopDashboardData?,
    onWhoopRefresh: () -> Unit,
    onOpenVitals: () -> Unit,
    demo: Boolean,
    connected: Boolean,
    onDemoToggle: () -> Unit,
    onOpenMonitor: () -> Unit,
) {
    val recoveryRecord = history?.latestRecovery?.record
    val cycleRecord = history?.currentCycle?.record
    val night = history?.lastNight
    val sleep = night?.record?.number(WhoopMeasure.TimeAsleep)?.let { millis ->
        SleepSummary(
            minutes = (millis / 60_000).toInt(),
            goalMinutes = night.record.number(WhoopMeasure.SleepNeed)?.let { (it / 60_000).toInt() },
            date = night.date,
            stages = listOf(WhoopMeasure.LightSleep, WhoopMeasure.DeepSleep, WhoopMeasure.RemSleep)
                .mapNotNull { stage -> night.record.number(stage)?.let { stage.label to (it / 60_000).toInt() } },
        )
    } ?: metrics.sleep
    val recovery = recoveryRecord?.number(WhoopMeasure.Recovery)?.roundToInt() ?: metrics.recovery
    val strain = cycleRecord?.number(WhoopMeasure.Strain) ?: metrics.strain
    val accountHrv = recoveryRecord?.number(WhoopMeasure.Hrv)
    val restingHeartRate = recoveryRecord?.number(WhoopMeasure.RestingHeartRate)?.roundToInt()
        ?: metrics.restingHeartRate

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, top = 12.dp, end = 18.dp, bottom = 20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                HealthScreenHeader("Today", demo, onDemoToggle)
                Text(
                    LocalDate.now().format(DateTimeFormatter.ofPattern("EEE, MMM d")),
                    color = Muted,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
        }
        item {
            TodayHeartRate(metrics.heartRate, metrics.strapBattery, demo, connected, onOpenMonitor)
        }
        if (!demo) {
            item { WhoopAccountControls(account, onOpenVitals, onWhoopRefresh) }
        }
        sleep?.let { sleep ->
            val shortfall = sleep.goalMinutes?.minus(sleep.minutes) ?: 0
            if (demo && shortfall > 0) {
                item {
                    DashboardCard {
                        Text("Sleep fell $shortfall min short of your goal", color = Gold)
                    }
                }
            }
        }
        if (recovery != null || strain != null) {
            item {
                DashboardCard {
                    Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        DatedScoreDial(
                            label = "Recovery",
                            value = recovery?.toString(),
                            scale = 100,
                            fraction = (recovery ?: 0) / 100f,
                            tint = when {
                                recovery == null || recovery >= 67 -> Green
                                recovery >= 34 -> Gold
                                else -> LowRecovery
                            },
                            sweep = 360f,
                            date = history?.latestRecovery?.date,
                            modifier = Modifier.weight(1f),
                        )
                        DatedScoreDial(
                            label = "Strain",
                            value = strain?.let { String.format(Locale.getDefault(), "%.1f", it) },
                            scale = 21,
                            fraction = (strain?.toFloat() ?: 0f) / 21f,
                            tint = ChartBlue,
                            sweep = 270f,
                            date = history?.currentCycle?.date,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }
        metrics.strainTarget?.let { target ->
            item {
                Text(
                    text = "Strain target $target",
                    modifier = Modifier.fillMaxWidth(),
                    textAlign = TextAlign.Center,
                    color = Muted,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
        metrics.readiness?.let { readiness ->
            item {
                DashboardCard {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Filled.CheckCircle, contentDescription = null, tint = Mint)
                        Text("Readiness $readiness", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
        if (demo || accountHrv != null || metrics.hrv != null || restingHeartRate != null || history != null) {
            item {
                Text(
                    "Vitals",
                    modifier = Modifier.semantics { heading() },
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
            }
            item {
                VitalCardRow { modifier ->
                    VitalCard(
                        label = if (accountHrv != null) "Night HRV" else "HRV",
                        value = (accountHrv ?: metrics.hrv)?.let { String.format(Locale.getDefault(), "%.0f", it) },
                        unit = "ms",
                        modifier = modifier,
                    )
                    VitalCard("Resting HR", restingHeartRate?.toString(), "bpm", modifier)
                }
            }
        }
        if (history != null) {
            item {
                AccountVitalCards(
                    temperature = recoveryRecord?.number(WhoopMeasure.SkinTemperature),
                    respiratoryRate = night?.record?.number(WhoopMeasure.RespiratoryRate),
                    bloodOxygen = recoveryRecord?.number(WhoopMeasure.BloodOxygen),
                )
            }
            item { WhoopLoadCard(history) }
            if (history.activities.isNotEmpty()) item { WhoopActivitiesCard(history) }
        }
        if (sleep != null) item { SleepCard(sleep) }
    }
}

@Composable
private fun TodayHeartRate(
    heartRate: Int?,
    battery: Int?,
    demo: Boolean,
    connected: Boolean,
    onOpenMonitor: () -> Unit,
) {
    DashboardCard {
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Filled.Favorite, contentDescription = null, tint = Mint)
            Text("Heart rate", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        }
        if (heartRate != null) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    heartRate.toString(),
                    style = MaterialTheme.typography.displaySmall,
                    fontWeight = FontWeight.SemiBold,
                )
                Text("bpm", color = Muted, style = MaterialTheme.typography.bodyMedium)
            }
        } else if (connected) {
            Text("Waiting for a heart rate reading", color = Muted)
        }
        if (!demo) {
            Text(
                if (connected) "Strap connected" else "Strap disconnected",
                color = if (connected) Mint else Muted,
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        battery?.let {
            Text("Strap battery $it%", color = Muted, style = MaterialTheme.typography.bodySmall)
        }
        if (!demo && !connected) {
            Button(onClick = onOpenMonitor) { Text("Connect a strap") }
        }
    }
}

@Composable
internal fun WhoopAccountControls(
    account: WhoopAccountUi,
    onOpenVitals: () -> Unit,
    onRefresh: () -> Unit,
) {
    if (account.connected) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                if (account.busy) "Refreshing WHOOP data…" else "WHOOP account",
                color = Mint,
                style = MaterialTheme.typography.labelLarge,
                modifier = Modifier.weight(1f),
            )
            TextButton(enabled = !account.busy, onClick = onRefresh) { Text("Refresh") }
        }
    } else {
        DashboardCard {
            Text(
                "WHOOP account",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            Text("Sync sleep, recovery, and activity.", color = Muted)
            OutlinedButton(onClick = onOpenVitals) { Text("Open Vitals") }
        }
    }
    account.message?.let { Text(it, color = MaterialTheme.colorScheme.error) }
}

@Composable
private fun DatedScoreDial(
    label: String,
    value: String?,
    scale: Int,
    fraction: Float,
    tint: Color,
    sweep: Float,
    date: LocalDate?,
    modifier: Modifier,
) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        ScoreDial(label, value, scale, fraction, tint, sweep, Modifier.fillMaxWidth())
        date?.let {
            Text(it.whoopDate(), color = Muted, style = MaterialTheme.typography.labelSmall)
        }
    }
}

@Composable
private fun WhoopLoadCard(data: WhoopDashboardData) {
    val cycle = data.currentCycle ?: return
    val steps = cycle.record.number(WhoopMeasure.Steps)
    val kilojoules = cycle.record.number(WhoopMeasure.Energy)
    if (steps == null && kilojoules == null) return

    DashboardCard {
        Text("Today's load", color = Mint, style = MaterialTheme.typography.titleMedium)
        Text("WHOOP cycle started ${cycle.date.whoopDate()}", color = Muted)
        steps?.let { Text("${NumberFormat.getIntegerInstance().format(it)} steps") }
        kilojoules?.let { Text("${NumberFormat.getIntegerInstance().format(it / 4.184)} kcal") }
    }
}

@Composable
private fun WhoopActivitiesCard(data: WhoopDashboardData) {
    if (data.activities.isEmpty()) return
    DashboardCard {
        Text("Activities", color = Mint, style = MaterialTheme.typography.titleMedium)
        for (activity in data.activities) {
            Text(activity.title, fontWeight = FontWeight.SemiBold)
            activity.period?.let { Text(it, color = Muted, style = MaterialTheme.typography.bodySmall) }
            activity.metrics.firstOrNull { it.label == "Workout strain" }?.let { Text("Strain ${it.value}") }
        }
    }
}

@Composable
internal fun DemoDataChip(demo: Boolean, onToggle: () -> Unit) {
    FilterChip(
        selected = demo,
        onClick = onToggle,
        label = { Text("Demo data") },
        border = FilterChipDefaults.filterChipBorder(
            enabled = true,
            selected = demo,
            borderColor = Muted,
            selectedBorderColor = Muted,
            selectedBorderWidth = 1.dp,
        ),
    )
}

@Composable
internal fun ScoreDial(
    label: String,
    value: String?,
    scale: Int,
    fraction: Float,
    tint: Color,
    sweep: Float,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier = modifier
            .aspectRatio(1f)
            .clearAndSetSemantics {
                contentDescription = if (value == null) {
                    "$label, unavailable"
                } else {
                    "$label, $value out of $scale"
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(modifier = Modifier.matchParentSize()) {
            val stroke = 9.dp.toPx()
            val diameter = size.minDimension - stroke
            val start = if (sweep == 360f) -90f else 135f
            val topLeft = Offset((size.width - diameter) / 2, (size.height - diameter) / 2)
            val bounds = Size(diameter, diameter)
            val style = Stroke(width = stroke, cap = StrokeCap.Round)
            drawArc(Outline, start, sweep, false, topLeft, bounds, style = style)
            if (fraction > 0f) {
                drawArc(tint, start, sweep * fraction.coerceIn(0f, 1f), false, topLeft, bounds, style = style)
            }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(value ?: "—", fontSize = 30.sp, fontWeight = FontWeight.Bold)
            Text(label, color = Muted, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

@Composable
private fun AccountVitalCards(temperature: Double?, respiratoryRate: Double?, bloodOxygen: Double?) {
    if (temperature == null && respiratoryRate == null && bloodOxygen == null) return
    VitalCardRow { modifier ->
        VitalCard("Skin temp", temperature?.let { String.format(Locale.getDefault(), "%.1f", it) }, "°C", modifier)
        VitalCard("Breathing", respiratoryRate?.let { String.format(Locale.getDefault(), "%.1f", it) }, "breaths/min", modifier)
        VitalCard("SpO₂", bloodOxygen?.let { String.format(Locale.getDefault(), "%.1f", it) }, "%", modifier)
    }
}

@Composable
private fun VitalCardRow(cards: @Composable (Modifier) -> Unit) {
    if (LocalDensity.current.fontScale >= 1.5f) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            cards(Modifier.fillMaxWidth())
        }
    } else {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            cards(Modifier.weight(1f))
        }
    }
}

@Composable
private fun VitalCard(label: String, value: String?, unit: String, modifier: Modifier) {
    DashboardCard(modifier = modifier) {
        Text(label, color = Mint, style = MaterialTheme.typography.labelMedium)
        Text(value ?: "—", fontSize = 25.sp, fontWeight = FontWeight.Bold)
        Text(unit, color = Muted, style = MaterialTheme.typography.labelSmall)
    }
}

@Composable
internal fun SleepCard(sleep: SleepSummary?) {
    DashboardCard {
        Text("Sleep", color = Mint, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        if (sleep == null) {
            Text("Sleep summary unavailable", color = Muted)
        } else {
            Text(
                text = "${sleep.minutes / 60}h ${sleep.minutes % 60}m",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
            )
            sleep.date?.let { Text(it.whoopDate(), color = Muted, style = MaterialTheme.typography.bodySmall) }
            sleep.goalMinutes?.takeIf { it > 0 }?.let { goal ->
                LinearProgressIndicator(
                    progress = { (sleep.minutes.toFloat() / goal).coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth(),
                    color = Mint,
                    trackColor = Outline,
                )
                val label = if (sleep.date == null) "Goal" else "WHOOP sleep need"
                Text("$label ${goal / 60}h ${goal % 60}m", color = Muted, style = MaterialTheme.typography.bodySmall)
            }
            for ((stage, minutes) in sleep.stages) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(stage, color = Muted)
                    Text("${minutes / 60}h ${minutes % 60}m", fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
internal fun DashboardCard(modifier: Modifier = Modifier.fillMaxWidth(), content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(20.dp),
        color = CardColor,
        border = BorderStroke(1.dp, Outline),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            content = content,
        )
    }
}
