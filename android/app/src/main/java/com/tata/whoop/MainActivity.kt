package com.tata.whoop

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.goterl.lazysodium.SodiumAndroid
import com.tata.whoop.account.WhoopAccount
import com.tata.whoop.ble.WhoopBle
import com.tata.whoop.ble.WhoopBleService
import com.tata.whoop.e2ee.E2EESync
import com.tata.whoop.e2ee.E2EEVault
import com.tata.whoop.store.WhoopStore
import com.tata.whoop.sync.DeviceSecretStore
import com.tata.whoop.sync.GoogleTokenProvider
import com.tata.whoop.sync.SyncClient
import com.tata.whoop.sync.SyncCrypto
import com.tata.whoop.sync.SyncEngine
import com.tata.whoop.sync.UrlHttpTransport
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private val whoopAccount by lazy { WhoopAccount.get(applicationContext) }
    private var whoopCallback by mutableIntStateOf(0)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receiveWhoopCallback(intent)
    }

    private fun receiveWhoopCallback(intent: Intent) {
        if (intent.action == Intent.ACTION_VIEW && whoopAccount.accept(intent.data)) whoopCallback++
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val systemBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(statusBarStyle = systemBarStyle, navigationBarStyle = systemBarStyle)
        // Android uses lazysodium-android → provide SodiumAndroid for the v2 (Argon2id) wrap KDF. v1 never reads it,
        // but iOS production envelopes are v2, so Android must be able to decrypt them.
        E2EESync.sodiumProvider = { SodiumAndroid() }
        WhoopStore.load(applicationContext)
        receiveWhoopCallback(intent)
        setContent {
            val diagnostics = remember { DiagnosticSession(this) }
            val scope = rememberCoroutineScope()
            val onConnect = rememberConnectStrap()
            val onStop = {
                WhoopBle.stop()
                WhoopBleService.stop(applicationContext)
            }
            val accountState by whoopAccount.state.collectAsStateWithLifecycle()
            GenieMaxApp(
                onConnect = onConnect,
                onStop = onStop,
                whoopAccount = accountState,
                whoopCallback = whoopCallback,
                onWhoopConnect = {
                    whoopAccount.connect { uri -> startActivity(Intent(Intent.ACTION_VIEW, uri)) }
                },
                onWhoopRefresh = whoopAccount::refresh,
                onWhoopDisconnect = whoopAccount::disconnect,
            ) { onBack ->
                WhoopDiagnosticScreen(diagnostics, scope, onConnect, onStop, onBack)
            }
        }
    }
}

private class DiagnosticSession(activity: Activity) {
    val googleTokenProvider by lazy { GoogleTokenProvider(activity) }
    var e2eeSelftestLine by mutableStateOf<String?>(null)
    var cloudSyncLine by mutableStateOf<String?>(null)
    var recoveryPhrase by mutableStateOf("")
}

@Composable
private fun rememberConnectStrap(): () -> Unit {
    val context = LocalContext.current

    fun connectIfPermitted() {
        if (requiredPermissions().all { permission ->
                ContextCompat.checkSelfPermission(context, permission) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
            }
        ) {
            WhoopBleService.start(context)
            WhoopBle.startScan(context)
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { connectIfPermitted() }

    return {
        val missing = requiredPermissions().filter { permission ->
            ContextCompat.checkSelfPermission(context, permission) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) connectIfPermitted() else permissionLauncher.launch(missing.toTypedArray())
    }
}

@Composable
private fun WhoopDiagnosticScreen(
    diagnostics: DiagnosticSession,
    scope: CoroutineScope,
    onConnect: () -> Unit,
    onStop: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val state by WhoopBle.state.collectAsStateWithLifecycle()
    val storeState by WhoopStore.state.collectAsStateWithLifecycle()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(20.dp)
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        OutlinedButton(onClick = onBack) { Text("Back to Monitor") }
        Text("Diagnostics", style = MaterialTheme.typography.headlineSmall)
        Text("Status: ${state.status}", style = MaterialTheme.typography.bodyLarge)

        Column {
            Text(
                text = state.hr?.toString() ?: "--",
                fontSize = 72.sp,
                fontWeight = FontWeight.Bold,
                lineHeight = 76.sp,
            )
            Text("bpm ${state.hrSource?.let { "($it)" } ?: ""}")
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            Button(onClick = onConnect) { Text("Connect / Scan") }
            OutlinedButton(onClick = { WhoopBle.buzz() }, enabled = state.connected) {
                Text("Buzz strap")
            }
        }
        OutlinedButton(onClick = onStop) { Text("Stop") }
        OutlinedButton(
            onClick = {
                val bytes = WhoopStore.snapshotBytes(context)
                val androidId = Settings.Secure.getString(
                    context.contentResolver,
                    Settings.Secure.ANDROID_ID,
                ) ?: "androidA"
                val result = SyncCrypto.selftest(
                    snapshot = bytes,
                    deviceId = androidId.ifEmpty { "androidA" },
                    deviceSecret = "device-secret",
                    recoveryPhrase = "correct horse battery staple",
                    updatedAt = System.currentTimeMillis() / 1000.0,
                )
                diagnostics.e2eeSelftestLine = "E2EE ${if (result.ok) "PASS" else "FAIL"}: ${result.detail}"
            },
        ) {
            Text("E2EE selftest")
        }

        Spacer(Modifier.height(4.dp))
        Text("Cloud Sync", style = MaterialTheme.typography.titleMedium)
        OutlinedTextField(
            value = diagnostics.recoveryPhrase,
            onValueChange = { diagnostics.recoveryPhrase = it },
            label = { Text("Recovery phrase") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Button(
            onClick = {
                val phrase = diagnostics.recoveryPhrase.trim()
                if (phrase.isEmpty()) {
                    diagnostics.cloudSyncLine = "enter a recovery phrase first"
                } else {
                    scope.launch {
                        diagnostics.cloudSyncLine = runCloudSync(
                            context.applicationContext,
                            diagnostics.googleTokenProvider,
                            phrase,
                        )
                    }
                }
            },
        ) {
            Text("Cloud Sync")
        }

        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("RMSSD: ${state.rmssd?.let { "%.1f ms".format(it) } ?: "--"}")
            Text("SDNN: ${state.sdnn?.let { "%.1f ms".format(it) } ?: "--"}")
            Text("Stress: ${state.stressSI ?: "--"}")
            Text("Battery: ${state.battery?.let { "$it%" } ?: "--"}")
            Text("Serial: ${state.serial ?: "--"}")
            Text("Firmware: ${state.firmware ?: "--"}")
            Text("HR packets: ${state.heartRatePackets}")
            Text("RR count: ${state.rrCount}")
            Text("Last frame: ${state.lastFrame ?: "--"}")
            Text("WHOOP history frames (type 47): ${state.historyFrameCount}")
            state.lastHistoryHeader?.let { Text("Last history frame: $it") }
        }

        Spacer(Modifier.height(4.dp))
        Text("Baselines (saved locally)", style = MaterialTheme.typography.titleMedium)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                "restHRV baseline: n=${storeState.restHrvN} " +
                    "mean=${"%.1f".format(storeState.restHrvMean)} ready=${storeState.restHrvReady}",
            )
            Text("restHR baseline: n=${storeState.restHrN}")
            Text("baseline day: ${storeState.restBaselineDate.ifEmpty { "--" }}")
            Text("saved: ${storeState.lastSavedMs?.let { relativeSaved(it) } ?: "--"}")
        }

        Spacer(Modifier.height(4.dp))
        Text("Log", style = MaterialTheme.typography.titleMedium)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            diagnostics.e2eeSelftestLine?.let { line ->
                Text(line, style = MaterialTheme.typography.bodySmall)
            }
            diagnostics.cloudSyncLine?.let { line ->
                Text(line, style = MaterialTheme.typography.bodySmall)
            }
            state.log.asReversed().forEach { line ->
                Text(line, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

private suspend fun runCloudSync(
    context: Context,
    googleTokenProvider: GoogleTokenProvider,
    recoveryPhrase: String,
): String {
    return try {
        if (googleTokenProvider.subject == null) {
            googleTokenProvider.signIn()
        }
        withContext(Dispatchers.IO) {
            val androidId = androidId(context)
            val client = SyncClient(
                "https://your-worker.example.workers.dev",
                googleTokenProvider,
                UrlHttpTransport(),
            )
            val nowMillis = System.currentTimeMillis()
            val result = SyncEngine(
                client = client,
                deviceId = androidId,
                deviceSecret = DeviceSecretStore.getOrCreate(context),
                recoveryPhrase = recoveryPhrase,
                node = androidId,
            ).sync(
                localSnapshot = WhoopStore.snapshotBytes(context),
                localUpdatedAt = nowMillis / 1000.0,
                nowMillis = nowMillis,
            )
            result.mergedSnapshot?.let { WhoopStore.replaceSnapshot(context, it) }
            "Cloud Sync ${result.outcome}; pushed=${result.pushedVersion != null}; " +
                "acct=${googleTokenProvider.subject?.let { accountIdShort(it) } ?: "--"}"
        }
    } catch (e: Exception) {
        "Cloud Sync FAILED: ${e.message ?: e::class.java.simpleName}"
    }
}

private fun androidId(context: Context): String =
    Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)
        ?.takeIf { it.isNotEmpty() }
        ?: "androidA"

private fun accountIdShort(subject: String): String =
    E2EEVault.makeAccountId("google", subject).take(8)

private fun requiredPermissions(): List<String> = buildList {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        add(Manifest.permission.BLUETOOTH_SCAN)
        add(Manifest.permission.BLUETOOTH_CONNECT)
    } else {
        add(Manifest.permission.ACCESS_FINE_LOCATION)
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        add(Manifest.permission.POST_NOTIFICATIONS)
    }
}

private fun relativeSaved(savedMs: Long): String {
    val elapsedSec = ((System.currentTimeMillis() - savedMs).coerceAtLeast(0L)) / 1000L
    return when {
        elapsedSec < 60 -> "just now"
        elapsedSec < 3600 -> "${elapsedSec / 60}m ago"
        elapsedSec < 86_400 -> "${elapsedSec / 3600}h ago"
        else -> "${elapsedSec / 86_400}d ago"
    }
}
