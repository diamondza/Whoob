# BLE protocol — WHOOP 5.0 strap (frame format, commands, decoding)

The contract for porting the WHOOP BLE layer to Android. **Source of truth (READ-ONLY):**
- `../whoop-app/WhoopCore/Sources/WhoopCore/WhoopFrame.swift` — frame builder + CRCs (pure).
- `../whoop-app/WhoopCore/Sources/WhoopCore/WhoopDecode.swift` — `WhoopRecord`, `WhoopDecode`, `Accum` (pure).
- `../whoop-app/WhoopCore/Sources/WhoopUI/WhoopBLE.swift` — the live CoreBluetooth client: UUIDs, commands,
  connection lifecycle, packet routing (NOT pure — this maps to the Android transport in P2b).

## Phase split
- **P2a — pure codec → `:core`** (no device needed). Port `WhoopFrame`, `WhoopDecode`
  (+ `WhoopRecord`), `Accum`. Golden-parity tested against `fixtures/golden/codec.json` (exported from the REAL
  Swift on the Mac, run over the REAL captured frames). Deterministic; parity is the bar exactly like P1.
- **P2b — Android transport → `:app` (or future `:ble`)** (LATER, needs a real WHOOP strap + adb). `BluetoothGatt`
  client + `BluetoothGattCallback` + foreground service. Feeds raw notification bytes → `Accum.feed` →
  `WhoopDecode.decode` → the `:core` algorithms. Documented in §7 but NOT ported in the P2a task.

---

## 1. Frame format (`WhoopFrame`) — V5, byte-exact
A built command frame = **8-byte header + payload**. All multi-byte fields are **little-endian** unless noted.

```
header (8 bytes): AA 01 <declaredLen u16 LE> 00 01 <crc16modbus(first 6 header bytes) u16 LE>
payload:          [35, seq, cmd] + data, zero-padded to a multiple of 4, then + crc32(payload-before-crc) u32 LE
declaredLen     = payload length (= total frame length − 8)
```

`build(seq, cmd, data)` algorithm (mirror exactly):
1. `p = [35, seq, cmd] + data`; while `p.count % 4 != 0` append `0`.
2. `cr = crc32(p)`; append the 4 LE bytes of `cr` to `p` → call it `pf`.
3. `dl = pf.count`; `h = [0xAA, 0x01, dl&0xFF, (dl>>8)&0xFF, 0x00, 0x01]`.
4. `hc = crc16modbus(h)` (over those 6 bytes); append `hc&0xFF`, `(hc>>8)&0xFF` to `h`.
5. return `h + pf`.

**CRC16/MODBUS** (init `0xFFFF`, poly `0xA001` reflected, no final xor):
```
c = 0xFFFF; for b in bytes { c ^= b; repeat 8: c = (c & 1) ? (c>>1)^0xA001 : c>>1 }; return c & 0xFFFF
```
**CRC32 / ISO-HDLC** (standard zlib: init `0xFFFFFFFF`, poly `0xEDB88320` reflected, final xor `0xFFFFFFFF`):
```
c = 0xFFFFFFFF; for b in bytes { c = table[(c ^ b) & 0xFF] ^ (c >> 8) }; return c ^ 0xFFFFFFFF
table[n] = fold n through poly 0xEDB88320 eight times
```
Known answers (in `codec.json` crc_cases): `crc16modbus("123456789") = 0x4B37`, `crc32("123456789") = 0xCBF43926`.
Byte-exact build anchors (in build_cases): haptic `build(0x02,19,[01 2f 98 00*8 01 00]) =
aa0114000001e1e1230213012f9800000000000000000100a090e5ad`; `build(0x01,34,[]) = aa0108000001e67123012200dbf3b335`.

Also port `hex(bytes)->String` (lowercase `%02x`) and `bytes(hex)->ByteArray` (used by tests).

## 2. Frame reassembly (`Accum`)
Stateful reassembler: feed raw BLE notification chunks (may split/merge frames), get back complete `AA`-frames.
`maxFrameLen = 8192`. `feed(chunk)`:
1. append chunk to internal buffer; loop:
2. find first `0xAA`. If none → clear buffer, stop. If at index `i>0` → drop the `i` leading bytes.
3. if `buf.count < 8` → stop (need full header). If `buf[1] != 0x01` → drop 1 byte, continue.
4. `declared = buf[2] | (buf[3]<<8)`; `flen = declared + 8`. If `flen > maxFrameLen` → drop 1 byte, continue.
5. if `buf.count < flen` → stop (frame incomplete). Else emit `buf[0..<flen]`, drop those bytes, continue.
Returns the list of complete frames produced by this feed (possibly empty or several).

## 3. Per-frame decode (`WhoopDecode.decode`) — pure, stateless
**Payload indexing convention:** an offset `off` reads the PAYLOAD, i.e. byte `frame[8 + off]`. Helpers (mirror):
`u8(f,off)=f[8+off]` · `u16le(f,off)=f[8+off] | f[8+off+1]<<8` · `i16le(f,off)= v=u16le; v>=0x8000 ? v-0x10000 : v`
· `u32le(f,off)= f[8+off] | f[8+off+1]<<8 | f[8+off+2]<<16 | f[8+off+3]<<24` (unsigned 32-bit).
`pt = u8(f,0)` (payload type), `k = u8(f,1)` (k-domain), `len = f.count - 8` (payload length).

`WhoopRecord` (sealed/enum, `Equatable`):
| record | guard | fields (offsets are into payload) |
|---|---|---|
| `realtimeHR(hr: Int)` | `pt==40` && `len>=9` | `hr = u8(f,8)` |
| `k18(tempC: Double, hr: Int, resp: Int, ts: u32)` | `pt==47 && k==18 && len>=67` | `tempC = i16le(f,65)/100.0`, `hr = u8(f,14)`, `resp = u8(f,35)`, `ts = u32le(f,7)` |
| `imu(nc, ax0, ay0, az0, gyroCount, gx0)` | `pt==43 && k==21 && len>=620` | `nc=u16le(f,14)` capped 100; if `len>=1236`: `gyroCount=u16le(f,622)` capped 100, `gx0=i16le(f,632)`; `ax0=i16le(f,20)/4096`, `ay0=i16le(f,220)/4096`, `az0=i16le(f,420)/4096` |
| `optical(samples: [u32])` | `(pt==43||pt==47) && k==20 && len==2132` | 25 samples: `u32le(f, 239 + 4*i)` for i in 0..<25 |
| `dataRange(head: u32, watermark: u32)` | `pt==36 && len>=22` | `head=u32le(f,14)`, `watermark=u32le(f,18)` |
| `other(pt, k, len)` | else | the three header values |
| `nil` (no record) | `f.count < 9` | return null |

Order of the `if` checks matters (first match wins); the realtimeHR/k18/imu/optical/dataRange guards are mutually
exclusive in practice but mirror the Swift order anyway. `accScale = 4096.0`.

**`imuBatch(f) -> (peak, mean)`** and **`imuPeakMag(f) = imuBatch(f).peak`**: only for `pt==43 && k==21 && len>=620`,
else `(0,0)`. `nc=u16le(f,14)` capped 100; if `nc<1` return `(0,0)`. For `i in 0..<nc`:
`ax=i16le(f,20+2i)/4096`, `ay=i16le(f,220+2i)/4096`, `az=i16le(f,420+2i)/4096`,
`m = abs(sqrt(ax²+ay²+az²) − 1)`; track `peak=max`, `sum+=m`. Return `(peak, sum/nc)`.
(k21 golden: peak `0.04006387743650364`, mean `0.029076391905293705`.)

## 4. Commands (P2b transport — documented here; NOT in the P2a port)
Frame = `build(seq, cmd, data)`; `seq` increments per write (wraps at 256). Written to `CH_WRITE` with response.
The iOS app gates commands by a **safety matrix** (`bleWritePolicy`): most stream/flash/clock writes are **lab-only**
(require an explicit user "BLE Lab Mode" toggle); only the benign user features below are unconditionally allowed.

| cmd | name | labOnly | payload |
|---|---|---|---|
| 19 | run haptic / buzz | **no** | `[01 2f 98 00 00 00 00 00 00 00 00 01 00]` (openwhoop `RunHapticPatternMaverick`, pattern `0x982f`) |
| 66 | set strap alarm | **no** | `[04 01] + unix_u32_LE + [00 00 2f 98 00 00 00 00 00 00 00 00 07 1e 00]` (one-shot) |
| 69 | disable strap alarm | **no** | `[]` |
| 14 | enable firmware events | yes | `[01]` — enables the Event channel (DoubleTap, charging) on `CH_N4` |
| 10 | set strap clock | yes | `unix_u32_LE` |
| 3 / 106 / 107 / 108 / 153 | enable realtime / IMU / optical / telemetry / extended stream | yes | `[1]` or `[1,1]` |
| 34 / 22 / 23 / 20 | flash/temp sync: get_data_range / send_historical / ack_watermark / abort | yes | see `syncTemp`/`runBackfill` |
| 29 | reboot strap | yes | `[]` |
| 98 | request extended battery | yes | `[]` |

Carry the **same safety matrix** to Android: keep stream/flash/clock/reboot writes behind a lab toggle; expose only
buzz + alarm to normal users. Do not invent new commands.

## 5. UUIDs
Custom service `fd4b0001-cce1-4033-93ce-002d5875f58a`: write `…0002`, notify `…0005` (primary stream), `…0003`,
`…0004` (firmware **Event** channel — DoubleTap/charging land here), `…0007`. Standard: HR service `180D` / char
`2A37`; Battery `180F` / `2A19` (u8 %); Device Info `180A` → serial `2A25`, firmware `2A26`, model `2A24`
(MG/5.0 detection), hardware rev `2A27` (`WG50_r52` = 5.0). All UTF-8 strings trimmed of control/whitespace.

## 6. Firmware Event channel (pt=48, on `CH_N4`)
A decoded frame with `frame[8]==48` (pt=48) and `frame.count>=11` carries `event = frame[10]` (payload[2]):
`7 = ChargingOn`, `8 = ChargingOff`, `0x0e (14) = DoubleTap` (interval-timer knock). On connect the strap REPLAYS
buffered events — the iOS app ignores the replay burst for ~4s after enabling (process charging-state always so the
current state is known, but debounce DoubleTap). This is transport-layer routing (P2b), not part of `decode`.

## 7. Connection lifecycle → Android transport (P2b, needs strap)
iOS (CoreBluetooth) flow to mirror with `BluetoothGatt`:
1. **Scan** all peripherals; match advertised name prefix `WHOOP` (e.g. `WHOOP 5AG0296841` → serial `5AG0296841`).
   Pick the preferred strap (`StrapRegistry`) or, if none set, any single WHOOP. Don't auto-adopt a new strap into a
   profile that already has data (mirror `adoptDecision`).
2. **Connect**; on connect discover services `[CUSTOM_SVC, HR_SVC, BATT_SVC, DIS_SVC]`.
3. **Discover characteristics**; cache the write char (`…0002`); `setNotifyValue(true)` on `…0005/0003/0004/0007`
   and HR `2A37`; subscribe + read Battery `2A19`; read DIS serial/fw/model/hw once.
4. ~2 s after discovering the custom service, send the enable sequence (lab-gated streams + cmd14 events + setClock).
5. **Notifications** → `Accum.feed(bytes)` → for each frame: route pt=48 events (§6), then `WhoopDecode.decode` →
   feed `:core` (HR/RR/IMU/optical). Standard HR `2A37` is decoded separately (flags+HR+RR @ 1/1024 s) — see
   `onStandardHR` in `WhoopBLE.swift`; that parsing also moves to `:core`/transport in P2b.
6. **Reconnect** on disconnect/fail. **Overnight capture**: Android needs a **foreground service**
   (type `connectedDevice`) + Doze/battery-optimization handling — the equivalent of iOS state restoration
   (`CBCentralManagerOptionRestoreIdentifierKey`). Runtime perms (API 31+): `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`.
7. Live device testing: install/launch on a real Android phone via adb (logcat/screencap), with the strap
   powered and any other app that holds the strap's BLE link closed (single BLE link).

## 8. Parity hazards (Kotlin) — apply in P2a
- **Byte signedness is THE hazard.** Android delivers `ByteArray` (signed `Byte`, −128..127). Every payload read
  must mask: `f[i].toInt() and 0xFF`. Implement `u8/u16le/i16le/u32le` with masking; never read a `Byte` as a raw Int.
- **u32 values** (`ts`, `head`, `watermark`, optical `samples`) exceed `Int` range → use **`Long`** (`… and 0xFFFFFFFFL`).
  `i16le` sign-extends (the `v>=0x8000 ? v-0x10000 : v` rule) — keep it `Int`.
- **CRCs**: accumulate in `Int`/`Long` with masking; expose `crc16modbus` and `crc32` returning unsigned values
  (compare as `Long` in tests, e.g. `0xCBF43926L`). When emitting the 4 LE crc32 bytes in `build`, mask each byte.
- **`build` returns `ByteArray`**; compare via the lowercase-hex string in tests (sidesteps signedness in asserts).
- **`seq` wrap**: `(seq + 1) and 0xFF` (transport state, P2b — not in the pure golden, which takes `seq` as a param).
- Keep all of this in **`:core`** (no `android.*`); `ByteArray`/`kotlin.math` are fine.

## 9. Golden fixture — `fixtures/golden/codec.json`
Exported by `android/tools/whoopcodec-golden-export/` (real Swift, real captured frames). Sections:
- `decode_cases[]`: `{name, hex, expected:{kind, …fields}}` for every record type (`k2/k18/k21/k20/type36` real
  frames + `short_k2_nil`/`empty_nil`). k21 also has `imuBatch:{peak,mean,peakMag}`. `expected.kind=="nil"` ⇒ decode
  returns null. u32 fields (`ts/head/watermark`, optical `samples`) are plain JSON ints → assert as `Long`.
- `build_cases[]`: `{seq, cmd, data:[int], hex}` → assert `hex(build(seq,cmd,data)) == hex`.
- `crc_cases[]`: `{name, input:[int], crc16modbus, crc32}` → assert both (as `Long`).
- `accum_cases[]`: `{name, chunks:[hex], expected:[hex]}` → feed each chunk in order through ONE `Accum`, collect all
  emitted frames, assert the emitted hex list equals `expected`.
Replay EVERY case and assert EVERY field (element-by-element for arrays); use `else -> error(...)` for unknown kinds
so a malformed/uncovered case FAILS. Reuse `GoldenFixtures.kt` helpers (`goldenFixture`, `assertClose`).
