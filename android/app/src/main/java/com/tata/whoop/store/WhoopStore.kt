package com.tata.whoop.store

import android.content.Context
import com.tata.whoop.core.PersistedStateDoc
import com.tata.whoop.core.RollingBaseline
import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object WhoopStore {
    data class StoreState(
        val loaded: Boolean = false,
        val restHrvN: Int = 0,
        val restHrvMean: Double = 0.0,
        val restHrvReady: Boolean = false,
        val restHrN: Int = 0,
        val restBaselineDate: String = "",
        val lastSavedMs: Long? = null,
    )

    private val mutableState = MutableStateFlow(StoreState())
    val state: StateFlow<StoreState> = mutableState.asStateFlow()

    private var doc: PersistedStateDoc? = null

    @Synchronized
    fun load(context: Context) {
        val file = stateFile(context)
        val loadedDoc = if (file.exists()) {
            PersistedStateDoc.parse(file.readText(StandardCharsets.UTF_8))
        } else {
            defaultDoc()
        }
        doc = loadedDoc
        publish(loadedDoc, if (file.exists()) file.lastModified() else state.value.lastSavedMs)
    }

    @Synchronized
    fun save(context: Context) {
        save(context, System.currentTimeMillis())
    }

    @Synchronized
    fun snapshotBytes(context: Context): ByteArray {
        if (doc == null) load(context)
        val currentDoc = doc ?: defaultDoc().also { doc = it }
        return currentDoc.toJson().toByteArray(StandardCharsets.UTF_8)
    }

    @Synchronized
    fun replaceSnapshot(context: Context, bytes: ByteArray) {
        doc = PersistedStateDoc.parse(bytes.toString(StandardCharsets.UTF_8))
        save(context, System.currentTimeMillis())
    }

    @Synchronized
    fun recordDailyResting(
        context: Context,
        todayIso: String,
        restingHrv: Double,
        restingHr: Double,
    ) {
        if (doc == null) load(context)
        val currentDoc = doc ?: return
        if (currentDoc.getString("restBaselineDate") == todayIso) return

        val hrv = currentDoc.baseline("restHRVBaseline") ?: RollingBaseline(alpha = RESTING_ALPHA)
        hrv.update(restingHrv)
        currentDoc.setBaseline("restHRVBaseline", hrv)

        val hr = currentDoc.baseline("restHRBaseline") ?: RollingBaseline(alpha = RESTING_ALPHA)
        hr.update(restingHr)
        currentDoc.setBaseline("restHRBaseline", hr)

        currentDoc.setString("restBaselineDate", todayIso)
        save(context, System.currentTimeMillis())
    }

    private fun save(context: Context, nowMs: Long) {
        val currentDoc = doc ?: return
        val file = stateFile(context)
        val tmp = File(file.parentFile, "${file.name}.tmp")

        tmp.writeText(currentDoc.toJson(), StandardCharsets.UTF_8)
        try {
            Files.move(
                tmp.toPath(),
                file.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
        publish(currentDoc, nowMs)
    }

    private fun publish(currentDoc: PersistedStateDoc, lastSavedMs: Long?) {
        val hrv = currentDoc.baseline("restHRVBaseline")
        val hr = currentDoc.baseline("restHRBaseline")
        mutableState.value = StoreState(
            loaded = true,
            restHrvN = hrv?.n ?: 0,
            restHrvMean = hrv?.mean ?: 0.0,
            restHrvReady = hrv?.ready ?: false,
            restHrN = hr?.n ?: 0,
            restBaselineDate = currentDoc.getString("restBaselineDate").orEmpty(),
            lastSavedMs = lastSavedMs,
        )
    }

    private fun stateFile(context: Context): File =
        File(context.applicationContext.filesDir, STATE_FILE)

    private fun defaultDoc(): PersistedStateDoc =
        PersistedStateDoc.parse(
            """
            {
              "hrvBaseline":{"alpha":0.25,"n":0,"mean":0,"variance":0},
              "rhrBaseline":{"alpha":0.0645,"n":0,"mean":0,"variance":0},
              "respBaseline":{"alpha":0.0645,"n":0,"mean":0,"variance":0},
              "sleepBaseline":{"alpha":0.0645,"n":0,"mean":0,"variance":0},
              "tempBaseline":{"alpha":0.0645,"n":0,"mean":0,"variance":0},
              "restHRBaseline":{"alpha":0.13,"n":0,"mean":0,"variance":0},
              "restHRVBaseline":{"alpha":0.13,"n":0,"mean":0,"variance":0},
              "restTempBaseline":{"alpha":0.13,"n":0,"mean":0,"variance":0},
              "restBaselineDate":""
            }
            """.trimIndent(),
        )

    private const val STATE_FILE = "whoop_state.json"
    private const val RESTING_ALPHA = 0.13
}
