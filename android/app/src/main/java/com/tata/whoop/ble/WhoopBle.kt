package com.tata.whoop.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import com.tata.whoop.core.Accum
import com.tata.whoop.core.HRV
import com.tata.whoop.core.StandardHR
import com.tata.whoop.core.WhoopDecode
import com.tata.whoop.core.WhoopFrame
import com.tata.whoop.core.WhoopRecord
import com.tata.whoop.store.WhoopStore
import java.nio.charset.StandardCharsets
import java.time.LocalDate
import java.util.UUID
import kotlin.math.abs
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object WhoopBle {
    data class LiveState(
        val connected: Boolean = false,
        val status: String = "idle",
        val hr: Int? = null,
        val hrSource: String? = null,
        val battery: Int? = null,
        val serial: String? = null,
        val firmware: String? = null,
        val rrCount: Int = 0,
        val rmssd: Double? = null,
        val sdnn: Double? = null,
        val stressSI: Int? = null,
        val lastFrame: String? = null,
        val log: List<String> = emptyList(),
    )

    private val mutableState = MutableStateFlow(LiveState())
    val state: StateFlow<LiveState> = mutableState.asStateFlow()

    private val mainHandler = Handler(Looper.getMainLooper())
    private val accum = Accum()
    private val rrBuf = ArrayList<Double>()
    private val opQueue = ArrayDeque<() -> Unit>()
    private val opLock = Any()

    private var appContext: Context? = null
    private var gatt: BluetoothGatt? = null
    private var writeChar: BluetoothGattCharacteristic? = null
    private var seq = 0
    private var scanning = false
    private var opInFlight = false
    private var intendedActive = false
    private var reconnectPending = false
    private var reconnectBackoffMs = RECONNECT_INITIAL_DELAY_MS
    private var adapterStateReceiverRegistered = false
    private var watchdogRunning = false

    @SuppressLint("MissingPermission")
    fun startScan(context: Context) {
        val ctx = context.applicationContext
        appContext = ctx
        intendedActive = true
        registerAdapterStateReceiver(ctx)
        startWatchdog()
        startScanInternal()
    }

    @SuppressLint("MissingPermission")
    private fun startScanInternal() {
        val ctx = appContext ?: return
        if (!hasBlePermissions(ctx)) {
            setStatus("missing BLE permission")
            return
        }
        val manager = ctx.getSystemService(BluetoothManager::class.java)
        val adapter = manager?.adapter
        if (adapter == null) {
            setStatus("bluetooth unavailable")
            return
        }
        if (!adapter.isEnabled) {
            setStatus("bluetooth off")
            return
        }
        val scanner = adapter.bluetoothLeScanner
        if (scanner == null) {
            setStatus("scanner unavailable")
            return
        }

        stopScanInternal(ctx)
        scanner.startScan(scanCallback)
        scanning = true
        reconnectBackoffMs = RECONNECT_INITIAL_DELAY_MS
        setStatus("scanning")
        appendLog("scan started")
    }

    fun buzz() {
        write(
            cmd = 19,
            data = byteArrayOf(
                0x01,
                0x2f,
                0x98.toByte(),
                0,
                0,
                0,
                0,
                0,
                0,
                0,
                0,
                0x01,
                0x00,
            ),
        )
    }

    @SuppressLint("MissingPermission")
    fun stop() {
        intendedActive = false
        reconnectPending = false
        watchdogRunning = false
        mainHandler.removeCallbacks(reconnectRunnable)
        mainHandler.removeCallbacks(watchdogRunnable)
        appContext?.let { stopScanInternal(it) }
        unregisterAdapterStateReceiver()
        clearQueue()
        gatt?.close()
        gatt = null
        writeChar = null
        seq = 0
        rrBuf.clear()
        mutableState.value = LiveState(status = "idle")
    }

    fun hasBlePermissions(context: Context): Boolean {
        val required = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        return required.all { permission ->
            ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopScanInternal(context: Context) {
        if (!scanning) return
        if (!hasBlePermissions(context)) return
        val scanner = context.getSystemService(BluetoothManager::class.java)
            ?.adapter
            ?.bluetoothLeScanner
        scanner?.stopScan(scanCallback)
        scanning = false
    }

    private val scanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val ctx = appContext ?: return
            if (!hasBlePermissions(ctx)) return
            val name = result.device.name ?: return
            if (!name.uppercase().startsWith("WHOOP")) return

            stopScanInternal(ctx)
            val serial = name.removePrefix("WHOOP").trim().ifEmpty { null }
            mutableState.updateCopy {
                copy(serial = serial ?: this.serial, status = "connecting")
            }
            appendLog("found $name")
            gatt = result.device.connectGatt(ctx, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
        }

        override fun onScanFailed(errorCode: Int) {
            scanning = false
            setStatus("scan failed $errorCode")
            appendLog("scan failed $errorCode")
            if (intendedActive) scheduleReconnect()
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                this@WhoopBle.gatt = gatt
                reconnectPending = false
                reconnectBackoffMs = RECONNECT_INITIAL_DELAY_MS
                mainHandler.removeCallbacks(reconnectRunnable)
                mutableState.updateCopy { copy(connected = true, status = "discovering") }
                appendLog("connected")
                if (!gatt.discoverServices()) {
                    setStatus("discover failed to start")
                }
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                clearQueue()
                writeChar = null
                this@WhoopBle.gatt = null
                mutableState.updateCopy { copy(connected = false, status = "disconnected") }
                appendLog("disconnected")
                gatt.close()
                if (intendedActive) scheduleReconnect()
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                setStatus("service discovery failed $status")
                appendLog("service discovery failed $status")
                return
            }

            this@WhoopBle.gatt = gatt
            writeChar = null
            // The custom fd4b service is ENCRYPTED — touching it (notify-enable or write) on a strap we are not
            // bonded to makes the firmware terminate the link (HCI status 0x16). The standard HR service 0x2A37 and
            // the DIS/battery reads are OPEN. So when unbonded, subscribe only to the open HR + read open device info
            // → a stable live-HR stream. The custom full-tier (events, buzz) needs the WHOOP bond (P2b follow-up).
            @SuppressLint("MissingPermission")
            val bonded = gatt.device.bondState == BluetoothDevice.BOND_BONDED
            val customNotifyUuids = setOf(
                WhoopUuids.CH_NOTIFY,
                WhoopUuids.CH_N3,
                WhoopUuids.CH_N4,
                WhoopUuids.CH_N7,
            )
            val readUuids = setOf(
                WhoopUuids.BATT_CHAR,
                WhoopUuids.DIS_SERIAL,
                WhoopUuids.DIS_FW,
                WhoopUuids.DIS_MODEL,
                WhoopUuids.DIS_HW,
            )

            for (service in gatt.services.orEmpty()) {
                for (ch in service.characteristics.orEmpty()) {
                    when {
                        ch.uuid == WhoopUuids.CH_WRITE -> writeChar = ch
                        ch.uuid == WhoopUuids.HR_CHAR -> enqueueEnableNotify(gatt, ch)
                        ch.uuid in customNotifyUuids ->
                            if (bonded) enqueueEnableNotify(gatt, ch)
                            else appendLog("skip custom notify ${ch.uuid.short()} (not bonded)")
                        ch.uuid in readUuids -> enqueueRead(gatt, ch)
                    }
                }
            }

            mutableState.updateCopy { copy(status = "subscribing") }
            appendLog(if (bonded) "services ready (bonded)" else "services ready (open HR only — not bonded)")
            if (bonded && writeChar != null) {
                mainHandler.postDelayed({
                    write(cmd = 14, data = byteArrayOf(1))
                    appendLog("event enable queued")
                }, ENABLE_EVENTS_DELAY_MS)
            }
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                appendLog("descriptor ${descriptor.characteristic.uuid.short()} failed $status")
            }
            completeGattOp()
        }

        @Deprecated("Deprecated in Android 13")
        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            @Suppress("DEPRECATION")
            handleCharacteristicRead(characteristic, characteristic.value ?: byteArrayOf(), status)
            completeGattOp()
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            handleCharacteristicRead(characteristic, value, status)
            completeGattOp()
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                appendLog("write ${characteristic.uuid.short()} failed $status")
            }
            completeGattOp()
        }

        @Deprecated("Deprecated in Android 13")
        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            @Suppress("DEPRECATION")
            handleNotification(characteristic.uuid, characteristic.value ?: byteArrayOf())
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            handleNotification(characteristic.uuid, value)
        }
    }

    private fun handleCharacteristicRead(
        characteristic: BluetoothGattCharacteristic,
        value: ByteArray,
        status: Int,
    ) {
        if (status != BluetoothGatt.GATT_SUCCESS) {
            appendLog("read ${characteristic.uuid.short()} failed $status")
            return
        }
        when (characteristic.uuid) {
            WhoopUuids.BATT_CHAR -> {
                val battery = value.firstOrNull()?.toInt()?.and(0xFF)
                mutableState.updateCopy { copy(battery = battery) }
                appendLog("battery ${battery ?: "--"}")
            }
            WhoopUuids.DIS_SERIAL -> {
                val serial = value.trimmedUtf8()
                if (serial.isNotEmpty()) mutableState.updateCopy { copy(serial = serial) }
                appendLog("serial $serial")
            }
            WhoopUuids.DIS_FW -> {
                val firmware = value.trimmedUtf8()
                mutableState.updateCopy { copy(firmware = firmware) }
                appendLog("firmware $firmware")
            }
            WhoopUuids.DIS_MODEL -> appendLog("model ${value.trimmedUtf8()}")
            WhoopUuids.DIS_HW -> appendLog("hardware ${value.trimmedUtf8()}")
        }
    }

    private fun handleNotification(uuid: UUID, bytes: ByteArray) {
        if (uuid == WhoopUuids.HR_CHAR) {
            val sample = StandardHR.parse(bytes) ?: return
            rrBuf.addAll(sample.rr)
            while (rrBuf.size > 120) rrBuf.removeAt(0)

            val clean = if (rrBuf.isNotEmpty()) {
                val sorted = rrBuf.sorted()
                val med = sorted[sorted.size / 2]
                rrBuf.filter { abs(it - med) <= 0.2 * med }
            } else {
                emptyList()
            }
            val metrics = if (clean.size >= 3) HRV.metrics(clean) else null
            val stress = HRV.baevskySI(clean)

            mutableState.updateCopy {
                copy(
                    hr = sample.hr,
                    hrSource = "standard",
                    rrCount = rrCount + sample.rr.size,
                    rmssd = metrics?.rmssd ?: rmssd,
                    sdnn = metrics?.sdnn ?: sdnn,
                    stressSI = stress ?: stressSI,
                    status = "streaming",
                )
            }
            if (metrics != null && stress != null) {
                // First SETTLED resting HRV of the day becomes that day's observation; refine to daily mean later.
                appContext?.let { ctx ->
                    WhoopStore.recordDailyResting(
                        ctx,
                        todayIso = LocalDate.now().toString(),
                        restingHrv = metrics.rmssd,
                        restingHr = sample.hr.toDouble(),
                    )
                }
            }
            return
        }

        for (frame in accum.feed(bytes)) {
            val domain = if (frame.size >= 10) {
                "${u8(frame, 8)}/${u8(frame, 9)}/${frame.size - 8}"
            } else {
                "short/${frame.size}"
            }

            if (frame.size >= 11 && u8(frame, 8) == 48) {
                when (val event = u8(frame, 10)) {
                    7 -> appendLog("event charging on")
                    8 -> appendLog("event charging off")
                    0x0e -> appendLog("event double tap")
                    else -> appendLog("event $event")
                }
            }

            when (val record = WhoopDecode.decode(frame)) {
                is WhoopRecord.RealtimeHR -> {
                    mutableState.updateCopy {
                        copy(
                            hr = record.hr,
                            hrSource = "k2",
                            lastFrame = domain,
                            status = "streaming",
                        )
                    }
                }
                is WhoopRecord.K18 -> {
                    mutableState.updateCopy {
                        copy(
                            hr = record.hr,
                            hrSource = "k18",
                            lastFrame = domain,
                            status = "streaming",
                        )
                    }
                }
                is WhoopRecord.Other -> {
                    mutableState.updateCopy { copy(lastFrame = domain, status = "streaming") }
                    appendLog("frame $domain")
                }
                null -> {
                    mutableState.updateCopy { copy(lastFrame = domain, status = "streaming") }
                    appendLog("frame nil $domain")
                }
                else -> {
                    mutableState.updateCopy { copy(lastFrame = domain, status = "streaming") }
                }
            }
        }
    }

    private fun enqueueEnableNotify(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic) {
        enqueueGattOp {
            if (!hasBlePermissions(appContext ?: return@enqueueGattOp completeGattOp())) {
                appendLog("notify ${ch.uuid.short()} missing permission")
                completeGattOp()
                return@enqueueGattOp
            }
            @SuppressLint("MissingPermission")
            val notificationSet = gatt.setCharacteristicNotification(ch, true)
            val desc = ch.getDescriptor(WhoopUuids.CCCD)
            if (!notificationSet || desc == null) {
                appendLog("notify ${ch.uuid.short()} unavailable")
                completeGattOp()
                return@enqueueGattOp
            }
            @SuppressLint("MissingPermission")
            val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                gatt.writeDescriptor(desc, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) ==
                    BluetoothStatusCodes.SUCCESS
            } else {
                @Suppress("DEPRECATION")
                desc.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                @Suppress("DEPRECATION")
                gatt.writeDescriptor(desc)
            }
            if (!started) {
                appendLog("notify ${ch.uuid.short()} failed to start")
                completeGattOp()
            }
        }
    }

    private fun enqueueRead(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic) {
        enqueueGattOp {
            if (!hasBlePermissions(appContext ?: return@enqueueGattOp completeGattOp())) {
                appendLog("read ${ch.uuid.short()} missing permission")
                completeGattOp()
                return@enqueueGattOp
            }
            @SuppressLint("MissingPermission")
            if (!gatt.readCharacteristic(ch)) {
                appendLog("read ${ch.uuid.short()} failed to start")
                completeGattOp()
            }
        }
    }

    private fun write(cmd: Int, data: ByteArray) {
        val currentGatt = gatt
        val currentWriteChar = writeChar
        if (currentGatt == null || currentWriteChar == null) {
            appendLog("write $cmd unavailable")
            return
        }

        val frame = WhoopFrame.build(seq, cmd, data)
        seq = (seq + 1) and 0xFF
        enqueueGattOp {
            if (!hasBlePermissions(appContext ?: return@enqueueGattOp completeGattOp())) {
                appendLog("write $cmd missing permission")
                completeGattOp()
                return@enqueueGattOp
            }
            @SuppressLint("MissingPermission")
            val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                currentGatt.writeCharacteristic(
                    currentWriteChar,
                    frame,
                    BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT,
                ) == BluetoothStatusCodes.SUCCESS
            } else {
                @Suppress("DEPRECATION")
                currentWriteChar.value = frame
                currentWriteChar.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                @Suppress("DEPRECATION")
                currentGatt.writeCharacteristic(currentWriteChar)
            }
            if (started) {
                appendLog("write cmd $cmd")
            } else {
                appendLog("write $cmd failed to start")
                completeGattOp()
            }
        }
    }

    private fun enqueueGattOp(operation: () -> Unit) {
        synchronized(opLock) {
            opQueue.addLast(operation)
        }
        runNextGattOp()
    }

    private fun runNextGattOp() {
        val operation = synchronized(opLock) {
            if (opInFlight) {
                null
            } else {
                opQueue.firstOrNull()?.also { opInFlight = true }
            }
        }
        operation?.invoke()
    }

    private fun completeGattOp() {
        synchronized(opLock) {
            if (opInFlight && opQueue.isNotEmpty()) opQueue.removeFirst()
            opInFlight = false
            if (opQueue.isEmpty() && mutableState.value.connected) {
                mutableState.updateCopy { copy(status = "ready") }
            }
        }
        runNextGattOp()
    }

    private fun clearQueue() {
        synchronized(opLock) {
            opQueue.clear()
            opInFlight = false
        }
    }

    private fun scheduleReconnect() {
        if (reconnectPending || !intendedActive) return
        val ctx = appContext ?: return
        if (mutableState.value.connected || scanning) return
        if (!hasBlePermissions(ctx)) {
            setStatus("missing BLE permission")
            return
        }
        if (!isBluetoothOn(ctx)) {
            setStatus("bluetooth off")
            return
        }

        reconnectPending = true
        val delayMs = reconnectBackoffMs
        reconnectBackoffMs = (reconnectBackoffMs * 2).coerceAtMost(RECONNECT_MAX_DELAY_MS)
        mutableState.updateCopy { copy(status = "reconnecting...") }
        appendLog("reconnecting in ${delayMs / 1000}s")
        mainHandler.postDelayed(reconnectRunnable, delayMs)
    }

    private val reconnectRunnable = Runnable {
        reconnectPending = false
        if (!intendedActive) return@Runnable
        val ctx = appContext ?: return@Runnable
        if (mutableState.value.connected || scanning) return@Runnable
        if (!hasBlePermissions(ctx)) {
            setStatus("missing BLE permission")
            return@Runnable
        }
        if (!isBluetoothOn(ctx)) {
            setStatus("bluetooth off")
            return@Runnable
        }

        appendLog("reconnecting...")
        startScanInternal()
    }

    private fun startWatchdog() {
        if (watchdogRunning) return
        watchdogRunning = true
        mainHandler.postDelayed(watchdogRunnable, WATCHDOG_INTERVAL_MS)
    }

    private val watchdogRunnable = object : Runnable {
        override fun run() {
            if (!intendedActive) {
                watchdogRunning = false
                return
            }
            val ctx = appContext
            if (
                ctx != null &&
                !mutableState.value.connected &&
                !scanning &&
                hasBlePermissions(ctx) &&
                isBluetoothOn(ctx)
            ) {
                scheduleReconnect()
            }
            mainHandler.postDelayed(this, WATCHDOG_INTERVAL_MS)
        }
    }

    private fun isBluetoothOn(context: Context): Boolean =
        context.getSystemService(BluetoothManager::class.java)
            ?.adapter
            ?.isEnabled == true

    private val adapterStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
            when (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)) {
                BluetoothAdapter.STATE_OFF -> handleBluetoothOff(context.applicationContext)
                BluetoothAdapter.STATE_ON -> if (intendedActive) scheduleReconnect()
            }
        }
    }

    private fun registerAdapterStateReceiver(context: Context) {
        if (adapterStateReceiverRegistered) return
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(adapterStateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            context.registerReceiver(adapterStateReceiver, filter)
        }
        adapterStateReceiverRegistered = true
    }

    private fun unregisterAdapterStateReceiver() {
        val ctx = appContext ?: return
        if (!adapterStateReceiverRegistered) return
        try {
            ctx.unregisterReceiver(adapterStateReceiver)
        } catch (_: IllegalArgumentException) {
            // Already unregistered by the framework; keep local state consistent.
        }
        adapterStateReceiverRegistered = false
    }

    @SuppressLint("MissingPermission")
    private fun handleBluetoothOff(context: Context) {
        if (scanning) {
            runCatching { stopScanInternal(context) }
            scanning = false
        }
        reconnectPending = false
        mainHandler.removeCallbacks(reconnectRunnable)
        clearQueue()
        writeChar = null
        gatt?.close()
        gatt = null
        mutableState.updateCopy { copy(connected = false, status = "bluetooth off") }
        appendLog("bluetooth off")
    }

    private fun setStatus(status: String) {
        mutableState.updateCopy { copy(status = status) }
        appendLog(status)
    }

    private fun appendLog(line: String) {
        mutableState.updateCopy {
            val next = (log + line).takeLast(MAX_LOG_LINES)
            copy(log = next)
        }
    }

    private inline fun MutableStateFlow<LiveState>.updateCopy(block: LiveState.() -> LiveState) {
        value = value.block()
    }

    private fun ByteArray.trimmedUtf8(): String =
        String(this, StandardCharsets.UTF_8).trim { it <= ' ' }

    private fun UUID.short(): String = toString().substring(4, 8)

    private fun u8(bytes: ByteArray, index: Int): Int = bytes[index].toInt() and 0xFF

    private const val ENABLE_EVENTS_DELAY_MS = 2_000L
    private const val RECONNECT_INITIAL_DELAY_MS = 2_000L
    private const val RECONNECT_MAX_DELAY_MS = 10_000L
    private const val WATCHDOG_INTERVAL_MS = 15_000L
    private const val MAX_LOG_LINES = 50
}
