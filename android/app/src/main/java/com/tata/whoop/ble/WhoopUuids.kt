package com.tata.whoop.ble

import java.util.UUID

object WhoopUuids {
    val CUSTOM_SVC: UUID = UUID.fromString("fd4b0001-cce1-4033-93ce-002d5875f58a")
    val CH_WRITE: UUID = UUID.fromString("fd4b0002-cce1-4033-93ce-002d5875f58a")
    val CH_NOTIFY: UUID = UUID.fromString("fd4b0005-cce1-4033-93ce-002d5875f58a")
    val CH_N3: UUID = UUID.fromString("fd4b0003-cce1-4033-93ce-002d5875f58a")
    val CH_N4: UUID = UUID.fromString("fd4b0004-cce1-4033-93ce-002d5875f58a")
    val CH_N7: UUID = UUID.fromString("fd4b0007-cce1-4033-93ce-002d5875f58a")
    val HR_SVC: UUID = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb")
    val HR_CHAR: UUID = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb")
    val BATT_SVC: UUID = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")
    val BATT_CHAR: UUID = UUID.fromString("00002a19-0000-1000-8000-00805f9b34fb")
    val DIS_SVC: UUID = UUID.fromString("0000180a-0000-1000-8000-00805f9b34fb")
    val DIS_SERIAL: UUID = UUID.fromString("00002a25-0000-1000-8000-00805f9b34fb")
    val DIS_FW: UUID = UUID.fromString("00002a26-0000-1000-8000-00805f9b34fb")
    val DIS_MODEL: UUID = UUID.fromString("00002a24-0000-1000-8000-00805f9b34fb")
    val DIS_HW: UUID = UUID.fromString("00002a27-0000-1000-8000-00805f9b34fb")
    val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
}
