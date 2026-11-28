package com.tata.whoop

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.tata.whoop.account.WhoopAccountUi
import com.tata.whoop.account.WhoopDashboardData
import com.tata.whoop.account.WhoopMeasure
import com.tata.whoop.account.WhoopPoint
import com.tata.whoop.account.whoopDate
import com.tata.whoop.core.Load
import com.tata.whoop.core.Scores
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

internal data class SampleDay(
    val strain: Double,
    val recovery: Int,
    val hrv: Int,
    val sleepMinutes: Int,
)

internal val SampleHistory = listOf(
    SampleDay(9.8, 62, 48, 406),
    SampleDay(13.3, 66, 51, 443),
    SampleDay(11.0, 61, 49, 412),
    SampleDay(15.7, 73, 57, 468),
    SampleDay(11.8, 57, 44, 384),
    SampleDay(7.4, 63, 50, 437),
    SampleDay(10.2, 70, 56, 445),
    SampleDay(14.6, 75, 61, 472),
    SampleDay(12.8, 68, 54, 425),
    SampleDay(8.6, 61, 49, 399),
    SampleDay(13.7, 74, 60, 457),
    SampleDay(15.2, 79, 67, 478),
    SampleDay(6.9, 64, 51, 414),
    SampleDay(12.4, 72, 58, 432),
)

private val SampleLoads = Scores.performanceModel(SampleHistory.map(SampleDay::strain))

private fun Double.decimal(): String = String.format(Locale.getDefault(), "%.1f", this)

private fun duration(minutes: Int): String = "${minutes / 60}h ${minutes % 60}m"

internal enum class CoachQuestion(val prompt: String) {
    Training("What do Fitness, Fatigue, and Form mean?"),
    Recovery("How did sample recovery change?"),
    Sleep("How much sleep was recorded?"),
}

@Composable
internal fun TrendsScreen(
    account: WhoopAccountUi,
    history: WhoopDashboardData?,
    onWhoopRefresh: () -> Unit,
    onOpenVitals: () -> Unit,
    demo: Boolean,
    onDemoToggle: () -> Unit,
    onAskCoach: (CoachQuestion) -> Unit,
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(18.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item { HealthScreenHeader("Trends", demo, onDemoToggle) }
        if (!demo) {
            item { WhoopAccountControls(account, onOpenVitals, onWhoopRefresh) }
            if (history != null) {
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        WhoopHistoryCards(history)
                    }
                }
            } else if (account.connected && !account.busy && account.message == null) {
                item { Text("Refresh to load your WHOOP history.") }
            }
        } else {
            item {
                TrainingLoadChart { onAskCoach(CoachQuestion.Training) }
            }
            item {
                RecoveryChart { onAskCoach(CoachQuestion.Recovery) }
            }
            item { StrainRecoveryChart() }
            item { TrendRecords() }
        }
    }
}

@Composable
private fun WhoopHistoryCards(history: WhoopDashboardData) {
    val colors = MaterialTheme.colorScheme
    Text(
        "${history.firstDay.whoopDate()} – ${history.today.whoopDate()}",
        color = colors.onSurfaceVariant,
        style = MaterialTheme.typography.bodySmall,
    )
    val metrics = listOf(
        WhoopMeasure.Recovery to colors.secondary,
        WhoopMeasure.Strain to ChartBlue,
        WhoopMeasure.TimeAsleep to colors.primary,
        WhoopMeasure.Hrv to colors.secondary,
        WhoopMeasure.RespiratoryRate to colors.primary,
        WhoopMeasure.SkinTemperature to colors.tertiary,
    )
    val plots = metrics.map { (measure, tint) -> Triple(measure, tint, history.series(measure)) }
    if (plots.all { (_, _, points) -> points.isEmpty() }) {
        DashboardCard {
            InsightHeading("WHOOP trends")
            Text("No chart data available for these dates.")
        }
        return
    }

    for ((measure, tint, points) in plots) {
        if (points.isNotEmpty()) WhoopMetricChart(history, measure, tint, points)
        if (measure == WhoopMeasure.Strain && history.strainRecovery.isNotEmpty()) {
            WhoopStrainRecoveryChart(history)
        }
    }
    WhoopTrendRecords(history)
}

@Composable
private fun WhoopMetricChart(
    history: WhoopDashboardData,
    measure: WhoopMeasure,
    tint: Color,
    points: List<WhoopPoint>,
) {
    val title = when (measure) {
        WhoopMeasure.Recovery -> "Recovery"
        WhoopMeasure.TimeAsleep -> "Sleep duration"
        WhoopMeasure.Hrv -> "Night HRV"
        else -> measure.label
    }
    val timeAsleep = measure == WhoopMeasure.TimeAsleep
    val pointsForChart = if (timeAsleep) points.map { it.copy(value = it.value / 3_600_000) } else points
    val values = pointsForChart.map(WhoopPoint::value)
    val range = when (measure) {
        WhoopMeasure.Recovery -> 0.0..100.0
        WhoopMeasure.Strain -> 0.0..21.0
        WhoopMeasure.TimeAsleep -> 0.0..maxOf(8.0, ceil(values.max()))
        else -> {
            val minimum = floor(values.min())
            minimum..maxOf(minimum + 1, ceil(values.max()))
        }
    }
    val latest = points.last()
    val dateRange = history.firstDay.toEpochDay().toDouble()..history.today.toEpochDay().toDouble()

    DashboardCard {
        InsightHeading(title)
        InsightValue(latest.date.whoopDate(), measure.format(latest.value))
        PlotFrame(
            verticalRange = range,
            firstLabel = history.firstDay.whoopDate(),
            lastLabel = history.today.whoopDate(),
            summary = "$title. " + points.joinToString(". ") { point ->
                "${point.date.whoopDate()}, ${measure.format(point.value)}"
            },
        ) {
            for ((previous, next) in pointsForChart.zipWithNext()) {
                if (previous.date.plusDays(1) == next.date) {
                    drawLine(
                        tint,
                        plotOffset(previous.date.toEpochDay().toDouble(), previous.value, dateRange, range),
                        plotOffset(next.date.toEpochDay().toDouble(), next.value, dateRange, range),
                        strokeWidth = 2.5.dp.toPx(),
                        cap = StrokeCap.Round,
                    )
                }
            }
            pointsForChart.forEach { point ->
                drawCircle(
                    tint, radius = 3.5.dp.toPx(),
                    center = plotOffset(point.date.toEpochDay().toDouble(), point.value, dateRange, range),
                )
            }
        }
    }
}

@Composable
private fun WhoopStrainRecoveryChart(history: WhoopDashboardData) {
    val points = history.strainRecovery
    val tint = MaterialTheme.colorScheme.primary
    val strain = 0.0..21.0
    val recovery = 0.0..100.0
    DashboardCard {
        InsightHeading("Strain × Recovery")
        Text("Each dot shows one WHOOP cycle", color = MaterialTheme.colorScheme.onSurfaceVariant)
        PlotFrame(
            verticalRange = strain,
            firstLabel = "0",
            lastLabel = "100 recovery",
            summary = "Strain versus recovery. ${points.size} matched WHOOP cycles.",
        ) {
            for (point in points) {
                drawCircle(tint, radius = 3.5.dp.toPx(), center = plotOffset(point.recovery, point.strain, recovery, strain))
            }
        }
    }
}

@Composable
private fun WhoopTrendRecords(history: WhoopDashboardData) {
    val records = listOfNotNull(
        history.series(WhoopMeasure.Strain).maxOfOrNull(WhoopPoint::value)
            ?.let { "Max strain" to WhoopMeasure.Strain.format(it) },
        history.series(WhoopMeasure.RestingHeartRate).minOfOrNull(WhoopPoint::value)
            ?.let { "Lowest RHR" to WhoopMeasure.RestingHeartRate.format(it) },
        history.series(WhoopMeasure.Hrv).maxOfOrNull(WhoopPoint::value)
            ?.let { "Highest HRV" to WhoopMeasure.Hrv.format(it) },
        history.series(WhoopMeasure.TimeAsleep).maxOfOrNull(WhoopPoint::value)
            ?.let { "Longest sleep" to WhoopMeasure.TimeAsleep.format(it) },
        history.series(WhoopMeasure.Steps).maxOfOrNull(WhoopPoint::value)
            ?.let { "Most steps" to WhoopMeasure.Steps.format(it) },
    )
    if (records.isEmpty()) return
    DashboardCard {
        InsightHeading("Records")
        records.forEach { (label, value) -> InsightValue(label, value) }
    }
}

private fun WhoopMeasure.format(value: Double): String = when (this) {
    WhoopMeasure.Recovery -> "${value.roundToInt()}%"
    WhoopMeasure.Hrv -> "${value.roundToInt()} ms"
    WhoopMeasure.RestingHeartRate -> "${value.roundToInt()} bpm"
    WhoopMeasure.RespiratoryRate -> "${value.decimal()} breaths/min"
    WhoopMeasure.SkinTemperature -> "${value.decimal()} °C"
    WhoopMeasure.TimeAsleep -> duration((value / 60_000).toInt())
    WhoopMeasure.Steps -> java.text.NumberFormat.getIntegerInstance().format(value)
    else -> value.decimal()
}

private data class ChartSeries(
    val label: String,
    val values: List<Double>,
    val tint: Color,
    val stroke: LinePattern = LinePattern.Solid,
)

private enum class LinePattern {
    Solid, Dashed, Dotted;

    fun effect(): PathEffect? = when (this) {
        Solid -> null
        Dashed -> PathEffect.dashPathEffect(floatArrayOf(16f, 10f))
        Dotted -> PathEffect.dashPathEffect(floatArrayOf(2f, 10f))
    }
}

@Composable
private fun TrainingLoadChart(onAskCoach: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val series = listOf(
        ChartSeries("Fitness (CTL)", SampleLoads.map(Load::ctl), colors.secondary),
        ChartSeries("Fatigue (ATL)", SampleLoads.map(Load::atl), colors.tertiary, LinePattern.Dashed),
        ChartSeries("Form (TSB)", SampleLoads.map(Load::tsb), ChartBlue, LinePattern.Dotted),
    )
    val values = series.flatMap { it.values }
    val bounds = floor(values.min() / 5) * 5..ceil(values.max() / 5) * 5
    DashboardCard {
        InsightHeading("Fitness / Fatigue / Form")
        Text("Training load over 14 sample days", color = colors.onSurfaceVariant)
        LinePlot(series, bounds)
        for (line in series) {
            ChartLegendRow(line)
        }
        TextButton(onClick = onAskCoach) { Text("Ask about training load") }
    }
}

@Composable
private fun RecoveryChart(onAskCoach: () -> Unit) {
    val recovery = SampleHistory.map { it.recovery.toDouble() }
    DashboardCard {
        InsightHeading("Recovery")
        Text("Daily scores out of 100", color = MaterialTheme.colorScheme.onSurfaceVariant)
        LinePlot(listOf(ChartSeries("Recovery", recovery, MaterialTheme.colorScheme.secondary)), 0.0..100.0)
        InsightValue("Latest sample", "${SampleHistory.last().recovery} / 100")
        TextButton(onClick = onAskCoach) { Text("Ask about recovery") }
    }
}

@Composable
private fun StrainRecoveryChart() {
    val tint = MaterialTheme.colorScheme.primary
    val strain = 0.0..21.0
    val recovery = 0.0..100.0
    DashboardCard {
        InsightHeading("Strain × Recovery")
        Text("Each dot shows one sample day", color = MaterialTheme.colorScheme.onSurfaceVariant)
        PlotFrame(
            verticalRange = strain,
            firstLabel = "0",
            lastLabel = "100 recovery",
            summary = "Scatter plot of recovery versus strain. Sample strain ranges from " +
                "${SampleHistory.minOf { it.strain }.decimal()} to ${SampleHistory.maxOf { it.strain }.decimal()}.",
        ) {
            SampleHistory.forEach { day ->
                drawCircle(tint, radius = 3.5.dp.toPx(), center = plotOffset(day.recovery.toDouble(), day.strain, recovery, strain))
            }
        }
    }
}

@Composable
private fun TrendRecords() {
    DashboardCard {
        InsightHeading("Records")
        InsightValue("Max strain", SampleHistory.maxOf { it.strain }.decimal())
        InsightValue("Highest HRV", "${SampleHistory.maxOf { it.hrv }} ms")
        InsightValue("Longest sleep", duration(SampleHistory.maxOf { it.sleepMinutes }))
    }
}

@Composable
private fun LinePlot(series: List<ChartSeries>, range: ClosedFloatingPointRange<Double>) {
    val lastDay = series.first().values.lastIndex
    val domain = 0.0..lastDay.toDouble()
    val summary = series.joinToString(". ") {
        "${it.label} went from ${it.values.first().decimal()} to ${it.values.last().decimal()}"
    }
    PlotFrame(range, "Day 1", "Day ${lastDay + 1}", summary) {
        for (line in series) {
            val path = Path()
            line.values.forEachIndexed { index, value ->
                val p = plotOffset(index.toDouble(), value, domain, range)
                if (index == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
            }
            drawPath(path, line.tint, style = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round, pathEffect = line.stroke.effect()))
        }
    }
}

@Composable
private fun PlotFrame(
    verticalRange: ClosedFloatingPointRange<Double>,
    firstLabel: String,
    lastLabel: String,
    summary: String,
    drawPlot: DrawScope.() -> Unit,
) {
    val grid = MaterialTheme.colorScheme.outline
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val middle = (verticalRange.start + verticalRange.endInclusive) / 2
    Row(
        modifier = Modifier.fillMaxWidth().height(156.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Column(
            modifier = Modifier.fillMaxHeight(),
            verticalArrangement = Arrangement.SpaceBetween,
            horizontalAlignment = Alignment.End,
        ) {
            for (value in listOf(verticalRange.endInclusive, middle, verticalRange.start)) {
                val label = if (value % 1.0 == 0.0) value.toInt().toString() else value.decimal()
                Text(label, color = muted, style = MaterialTheme.typography.labelSmall)
            }
        }
        Canvas(
            modifier = Modifier
                .weight(1f)
                .fillMaxHeight()
                .semantics { contentDescription = summary },
        ) {
            for (step in 0..2) {
                val y = 4.dp.toPx() + (size.height - 8.dp.toPx()) * step / 2
                drawLine(grid, Offset(4.dp.toPx(), y), Offset(size.width - 4.dp.toPx(), y), 1.dp.toPx())
            }
            drawPlot()
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(firstLabel, color = muted, style = MaterialTheme.typography.labelSmall)
        Text(lastLabel, color = muted, style = MaterialTheme.typography.labelSmall)
    }
}

private fun DrawScope.plotOffset(
    x: Double,
    y: Double,
    domain: ClosedFloatingPointRange<Double>,
    range: ClosedFloatingPointRange<Double>,
): Offset {
    val inset = 4.dp.toPx()
    val u = ((x - domain.start) / (domain.endInclusive - domain.start)).toFloat()
    val v = ((y - range.start) / (range.endInclusive - range.start)).toFloat()
    return Offset(inset + u * (size.width - 2 * inset), inset + (1 - v) * (size.height - 2 * inset))
}

@Composable
private fun ChartLegendRow(line: ChartSeries) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Canvas(Modifier.width(30.dp).height(10.dp)) {
            val y = size.height / 2
            drawLine(line.tint, Offset(0f, y), Offset(size.width, y), 2.5.dp.toPx(), StrokeCap.Round, line.stroke.effect())
        }
        Text(line.label, modifier = Modifier.weight(1f))
        Text(line.values.last().decimal(), fontWeight = FontWeight.Bold)
    }
}

@Composable
internal fun CoachScreen(
    demo: Boolean,
    metrics: DashboardMetrics,
    question: CoachQuestion?,
    onDemoToggle: () -> Unit,
    onChooseQuestion: (CoachQuestion) -> Unit,
    onCloseQuestion: () -> Unit,
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(18.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item { HealthScreenHeader("Coach", demo, onDemoToggle) }
        item {
            DashboardCard {
                InsightHeading("Ask the coach")
                if (demo) {
                    Text("Open a sample explanation based on the demo readings.")
                    Button(onClick = { onChooseQuestion(CoachQuestion.Training) }) { Text("Ask a sample question") }
                } else {
                    Text("AI chat is unavailable in this Android build.")
                    Button(onClick = onDemoToggle) { Text("Explore Demo data") }
                }
            }
        }
        item { ReadinessCard(metrics) }
        if (demo) {
            item {
                DashboardCard {
                    InsightHeading("Coaching insights")
                    for (topic in CoachQuestion.entries) {
                        OutlinedButton(
                            onClick = { onChooseQuestion(topic) },
                            modifier = Modifier.fillMaxWidth(),
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.onSurfaceVariant),
                        ) { Text(topic.prompt) }
                    }
                }
            }
            item { WeeklyReport() }
            item { SleepCard(metrics.sleep) }
        }
    }
    if (demo && question != null) CoachAnswerDialog(question, onCloseQuestion)
}

@Composable
private fun ReadinessCard(metrics: DashboardMetrics) {
    val score = metrics.readiness
    DashboardCard {
        InsightHeading("Today's readiness")
        if (score == null) {
            Text("Daily readiness is unavailable.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            metrics.heartRate?.let { InsightValue("Current heart rate", "$it bpm") }
            metrics.hrv?.let { InsightValue("Current HRV", "${it.roundToInt()} ms") }
        } else if (LocalDensity.current.fontScale >= 1.5f) {
            InsightValue("Readiness", "$score / 100")
            ReadinessDetails(metrics)
        } else {
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ScoreDial(
                    label = "Readiness",
                    value = "$score",
                    scale = 100,
                    fraction = score / 100f,
                    tint = MaterialTheme.colorScheme.secondary,
                    sweep = 360f,
                    modifier = Modifier.width(118.dp),
                )
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) { ReadinessDetails(metrics) }
            }
        }
    }
}

@Composable
private fun ReadinessDetails(metrics: DashboardMetrics) {
    metrics.recovery?.let { InsightValue("Recovery", "$it / 100") }
    metrics.hrv?.let { InsightValue("HRV", "${it.roundToInt()} ms") }
    metrics.sleep?.let { InsightValue("Sleep", duration(it.minutes)) }
}

@Composable
private fun WeeklyReport() {
    val first = SampleHistory.take(7)
    val second = SampleHistory.takeLast(7)
    DashboardCard {
        InsightHeading("This week vs last")
        Text("Sample weekly averages", color = MaterialTheme.colorScheme.onSurfaceVariant)
        InsightValue("Recovery", "${second.map { it.recovery }.average().roundToInt()} vs ${first.map { it.recovery }.average().roundToInt()}")
        InsightValue("Sleep", "${duration(second.map { it.sleepMinutes }.average().roundToInt())} vs ${duration(first.map { it.sleepMinutes }.average().roundToInt())}")
    }
}

@Composable
private fun CoachAnswerDialog(question: CoachQuestion, onClose: () -> Unit) {
    val latest = SampleHistory.last()
    val load = SampleLoads.last()
    val answer = when (question) {
        CoachQuestion.Training ->
            "Fitness (CTL) tracks longer-term load and Fatigue (ATL) tracks more recent load. " +
                "Form (TSB) is Fitness minus Fatigue. On the final sample day, these were " +
                "${load.ctl.decimal()}, ${load.atl.decimal()}, and ${load.tsb.decimal()}."
        CoachQuestion.Recovery ->
            "Sample recovery started at ${SampleHistory.first().recovery} and ended at ${latest.recovery} out of 100. " +
                "The highest sample score was ${SampleHistory.maxOf { it.recovery }}."
        CoachQuestion.Sleep ->
            "The final sample night recorded ${duration(latest.sleepMinutes)} of sleep. The seven-night sample " +
                "average was ${duration(SampleHistory.takeLast(7).map { it.sleepMinutes }.average().roundToInt())}."
    }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text(question.prompt) },
        text = {
            Column(
                Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("Sample explanation", color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
                Text(answer)
            }
        },
        confirmButton = { TextButton(onClick = onClose) { Text("Close") } },
    )
}

@Composable
private fun InsightHeading(title: String) {
    Text(
        title,
        modifier = Modifier.semantics { heading() },
        color = MaterialTheme.colorScheme.primary,
        style = MaterialTheme.typography.titleLarge,
        fontWeight = FontWeight.SemiBold,
    )
}

@Composable
private fun InsightValue(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, modifier = Modifier.weight(1f))
        Text(
            value,
            modifier = Modifier.weight(1f),
            textAlign = TextAlign.End,
            fontWeight = FontWeight.SemiBold,
        )
    }
}
