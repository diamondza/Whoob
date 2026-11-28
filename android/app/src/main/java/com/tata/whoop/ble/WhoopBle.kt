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
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanSettings
import android.bluetooth.le.ScanResult
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import com.tata.whoop.BuildConfig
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
        val heartRatePackets: Long = 0,
        val battery: Int? = null,
        val serial: String? = null,
        val firmware: String? = null,
        val model: String? = null,
        val rrCount: Int = 0,
        val rmssd: Double? = null,
        val sdnn: Double? = null,
        val stressSI: Int? = null,
        val lastFrame: String? = null,
        val historyFrameCount: Int = 0,
        val lastHistoryHeader: String? = null,
        val log: List<String> = emptyList(),
    )

    private val mutableState = MutableStateFlow(LiveState())
    val state: StateFlow<LiveState> = mutableState.asStateFlow()

    private val mainHandler = Handler(Looper.getMainLooper())
    private var accum = Accum()
    private val rrBuf = ArrayList<Double>()
    private val opQueue = ArrayDeque<() -> Unit>()
    private val opLock = Any()

    private var appContext: Context? = null
    private var gatt: BluetoothGatt? = null
    private var writeChar: BluetoothGattCharacteristic? = null
    private var seq = 0
    private var activeScan: ScanCallback? = null
    private var opInFlight = false
    private var intendedActive = false
    private var reconnectPending = false
    private val reconnect = StrapReconnect()
    private var reconnectDirect = false
    private var lastDevice: BluetoothDevice? = null
    private var advertisedName: String? = null
    private var connectedAtMs: Long? = null
    private var lastHeartRateLogMs: Long? = null
    private var adapterStateReceiverRegistered = false
    private var watchdogRunning = false

    @SuppressLint("MissingPermission")
    fun startScan(context: Context) {
        if (gatt != null || activeScan != null || reconnectPending) return
        val ctx = context.applicationContext
        appContext = ctx
        if (!intendedActive) reconnect.reset()
        intendedActive = true
        registerAdapterStateReceiver(ctx)
        startWatchdog()
        startScanInternal()
    }

    @SuppressLint("MissingPermission")
    private fun startScanInternal() {
        val ctx = appContext ?: return
        if (!intendedActive || activeScan != null || gatt != null) return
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

        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                if (activeScan !== this || !intendedActive || gatt != null || !hasBlePermissions(ctx)) return
                val name = result.device.name ?: result.scanRecord?.deviceName ?: return
                if (!name.startsWith("WHOOP", ignoreCase = true)) return

                stopScanInternal(ctx)
                lastDevice = result.device
                advertisedName = result.scanRecord?.deviceName ?: name
                val serial = name.drop("WHOOP".length).trim().ifEmpty { null }
                mutableState.updateCopy { copy(serial = serial ?: this.serial) }
                appendLog("found $name")
                connectDevice(ctx, result.device)
            }

            override fun onScanFailed(errorCode: Int) {
                if (activeScan !== this) return
                stopScanInternal(ctx)
                setStatus("scan failed $errorCode")
                scheduleReconnect()
            }
        }
        val filters = buildList {
            lastDevice?.let { add(ScanFilter.Builder().setDeviceAddress(it.address).build()) }
            advertisedName?.let { add(ScanFilter.Builder().setDeviceName(it).build()) }
        }
        activeScan = callback
        setStatus("scanning")
        try {
            if (filters.isEmpty()) scanner.startScan(callback)
            else scanner.startScan(filters, ScanSettings.Builder().build(), callback)
            mainHandler.postDelayed(scanTimeout, SCAN_TIMEOUT_MS)
        } catch (_: SecurityException) {
            stopScanInternal(ctx)
            setStatus("missing BLE permission")
        }
    }

    @SuppressLint("MissingPermission")
    private fun connectDevice(context: Context, device: BluetoothDevice) {
        if (!intendedActive || gatt != null) return
        setStatus("connecting")
        gatt = try {
            device.connectGatt(
                context, false, gattCallback, BluetoothDevice.TRANSPORT_LE,
                BluetoothDevice.PHY_LE_1M_MASK, mainHandler,
            )
        } catch (_: SecurityException) {
            setStatus("missing BLE permission")
            return
        }
        if (gatt == null) {
            setStatus("could not start GATT connection")
            scheduleReconnect()
        } else {
            mainHandler.postDelayed(connectTimeout, CONNECT_TIMEOUT_MS)
        }
    }

    private val scanTimeout = Runnable {
        val ctx = appContext ?: return@Runnable
        if (activeScan == null) return@Runnable
        stopScanInternal(ctx)
        setStatus("scan timed out")
        scheduleReconnect()
    }

    private val connectTimeout = Runnable {
        if (gatt != null) lostConnection("connection or service discovery timed out")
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

    fun stop() {
        intendedActive = false
        reconnectPending = false
        watchdogRunning = false
        mainHandler.removeCallbacks(reconnectRunnable)
        mainHandler.removeCallbacks(watchdogRunnable)
        appContext?.let(::stopScanInternal)
        unregisterAdapterStateReceiver()
        closeGatt()
        lastDevice = null
        advertisedName = null
        reconnect.reset()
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
        val callback = activeScan ?: return
        activeScan = null
        mainHandler.removeCallbacks(scanTimeout)
        if (!hasBlePermissions(context)) return
        val scanner = context.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeScanner
        runCatching { scanner?.stopScan(callback) }
    }

    @SuppressLint("MissingPermission")
    private fun closeGatt() {
        mainHandler.removeCallbacks(connectTimeout)
        mainHandler.removeCallbacks(expireHeartRate)
        val closing = gatt
        gatt = null
        connectedAtMs = null
        lastHeartRateLogMs = null
        writeChar = null
        clearQueue()
        accum = Accum()
        rrBuf.clear()
        seq = 0
        runCatching { closing?.close() }
    }

    private fun lostConnection(reason: String) {
        connectedAtMs?.let {
            if (SystemClock.elapsedRealtime() - it >= STABLE_CONNECTION_MS) reconnect.reset()
        }
        closeGatt()
        mutableState.updateCopy {
            copy(connected = false, status = "disconnected", hr = null, hrSource = null,
                rmssd = null, sdnn = null, stressSI = null)
        }
        appendLog(reason)
        scheduleReconnect()
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (this@WhoopBle.gatt !== gatt) return
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                connectedAtMs = SystemClock.elapsedRealtime()
                mutableState.updateCopy { copy(connected = true, status = "discovering") }
                appendLog("connected")
                if (!gatt.discoverServices()) lostConnection("could not start service discovery")
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                lostConnection("disconnected (GATT status $status)")
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            if (this@WhoopBle.gatt !== gatt) return
            if (status != BluetoothGatt.GATT_SUCCESS) {
                lostConnection("service discovery failed $status")
                return
            }
            mainHandler.removeCallbacks(connectTimeout)
            setStatus("subscribing")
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
                        ch.uuid == WhoopUuids.CH_WRITE && bonded -> writeChar = ch
                        ch.uuid == WhoopUuids.HR_CHAR -> enqueueEnableNotify(gatt, ch)
                        ch.uuid in customNotifyUuids ->
                            if (bonded) enqueueEnableNotify(gatt, ch)
                            else appendLog("skip custom notify ${ch.uuid.short()} (not bonded)")
                        ch.uuid in readUuids -> enqueueRead(gatt, ch)
                    }
                }
            }

            appendLog(if (bonded) "services ready (bonded)" else "services ready (open HR only — not bonded)")
            if (bonded && writeChar != null) {
                mainHandler.postDelayed({
                    if (this@WhoopBle.gatt === gatt) {
                        write(cmd = 14, data = byteArrayOf(1))
                        appendLog("event enable queued")
                    }
                }, ENABLE_EVENTS_DELAY_MS)
            }
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            if (this@WhoopBle.gatt !== gatt) return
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
            if (this@WhoopBle.gatt !== gatt) return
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
            if (this@WhoopBle.gatt !== gatt) return
            handleCharacteristicRead(characteristic, value, status)
            completeGattOp()
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            if (this@WhoopBle.gatt !== gatt) return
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
            if (this@WhoopBle.gatt !== gatt) return
            @Suppress("DEPRECATION")
            handleNotification(characteristic.uuid, characteristic.value ?: byteArrayOf())
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            if (this@WhoopBle.gatt !== gatt) return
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
            WhoopUuids.DIS_MODEL -> {
                val model = value.trimmedUtf8().take(64)
                mutableState.updateCopy { copy(model = model.ifEmpty { null }) }
                appendLog("model $model")
            }
            WhoopUuids.DIS_HW -> appendLog("hardware ${value.trimmedUtf8()}")
        }
    }

    private fun handleNotification(uuid: UUID, bytes: ByteArray) {
        if (uuid == WhoopUuids.HR_CHAR) {
            val sample = StandardHR.parse(bytes)?.takeIf { it.hr > 0 } ?: return
            recordHeartRate(sample.hr, "standard")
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

            if (frame.size >= 10 && u8(frame, 8) == 47) {
                val historyHeader = "header byte 5: ${u8(frame, 5)}, payload: $domain"
                mutableState.updateCopy {
                    copy(historyFrameCount = historyFrameCount + 1, lastHistoryHeader = historyHeader)
                }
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
                    if (record.hr > 0 && mutableState.value.hrSource != "standard") {
                        recordHeartRate(record.hr, "k2")
                    }
                    mutableState.updateCopy { copy(lastFrame = domain, status = "streaming") }
                }
                is WhoopRecord.K18 -> {
                    // Historical records have their own timestamp and do not refresh live HR.
                    mutableState.updateCopy { copy(lastFrame = domain, status = "streaming") }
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

    private val expireHeartRate = Runnable {
        mutableState.updateCopy { copy(hr = null, hrSource = null) }
        appendLog("heart rate values paused")
    }

    private fun recordHeartRate(value: Int, source: String) {
        mutableState.updateCopy {
            copy(hr = value, hrSource = source, heartRatePackets = heartRatePackets + 1, status = "streaming")
        }
        mainHandler.removeCallbacks(expireHeartRate)
        mainHandler.postDelayed(expireHeartRate, HR_TIMEOUT_MS)

        if (BuildConfig.DEBUG) {
            val now = SystemClock.elapsedRealtime()
            val lastLog = lastHeartRateLogMs
            if (lastLog == null || now - lastLog >= HR_LOG_INTERVAL_MS) {
                lastHeartRateLogMs = now
                Log.d("WhoobBle", "HR stream source=$source packets=${mutableState.value.heartRatePackets}")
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
        if (gatt != null || activeScan != null) return
        if (!hasBlePermissions(ctx)) {
            setStatus("missing BLE permission")
            return
        }
        if (!isBluetoothOn(ctx)) {
            setStatus("bluetooth off")
            return
        }

        reconnectPending = true
        val attempt = reconnect.next(lastDevice != null)
        reconnectDirect = attempt.direct
        mutableState.updateCopy { copy(status = "reconnecting...") }
        val message = "retry in ${attempt.delayMs / 1000}s (${if (attempt.direct) "known strap" else "scan"})"
        appendLog(message)
        if (BuildConfig.DEBUG) Log.d("WhoobBle", message)
        mainHandler.postDelayed(reconnectRunnable, attempt.delayMs)
    }

    private val reconnectRunnable = Runnable {
        reconnectPending = false
        if (!intendedActive) return@Runnable
        val ctx = appContext ?: return@Runnable
        if (gatt != null || activeScan != null) return@Runnable
        if (!hasBlePermissions(ctx)) {
            setStatus("missing BLE permission")
            return@Runnable
        }
        if (!isBluetoothOn(ctx)) {
            setStatus("bluetooth off")
            return@Runnable
        }

        val device = lastDevice
        if (reconnectDirect && device != null) connectDevice(ctx, device)
        else startScanInternal()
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
                gatt == null &&
                activeScan == null &&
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

    private fun handleBluetoothOff(context: Context) {
        stopScanInternal(context)
        reconnectPending = false
        mainHandler.removeCallbacks(reconnectRunnable)
        closeGatt()
        mutableState.updateCopy {
            copy(connected = false, status = "bluetooth off", hr = null, hrSource = null,
                rmssd = null, sdnn = null, stressSI = null)
        }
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
    private const val SCAN_TIMEOUT_MS = 15_000L
    private const val CONNECT_TIMEOUT_MS = 15_000L
    private const val STABLE_CONNECTION_MS = 15_000L
    private const val HR_TIMEOUT_MS = 12_000L
    private const val HR_LOG_INTERVAL_MS = 5_000L
    private const val WATCHDOG_INTERVAL_MS = 15_000L
    private const val MAX_LOG_LINES = 50
}
