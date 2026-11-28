import Foundation
import CoreBluetooth
import WhoopCore

// WhoopMac collector (M1+M2): scan WHOOP → connect → subscribe custom service fd4b0005 (auto-bond on
// encrypted access) → write enable frames → decode via WhoopCore → cmd23 temp sync → push to Firebase.
// Run from Terminal.app (which holds Bluetooth TCC) — BLE over SSH is TCC-blocked.
//   cd ~/whoop-app/WhoopCore && swift run WhoopMacCollector

let CUSTOM_SVC = CBUUID(string: "fd4b0001-cce1-4033-93ce-002d5875f58a")
let CH_WRITE   = CBUUID(string: "fd4b0002-cce1-4033-93ce-002d5875f58a")
let CH_NOTIFY  = CBUUID(string: "fd4b0005-cce1-4033-93ce-002d5875f58a")
let CH_N3      = CBUUID(string: "fd4b0003-cce1-4033-93ce-002d5875f58a")
let CH_N7      = CBUUID(string: "fd4b0007-cce1-4033-93ce-002d5875f58a")
let FIREBASE   = "https://your-firebase-project.example.com"
let BLE_WRITE_ENABLED = ProcessInfo.processInfo.environment["WHOOP_BLE_LAB_WRITE"] == "1"
let CLOUD_WRITE_ENABLED = ProcessInfo.processInfo.environment["WHOOP_FIREBASE_LAB_WRITE"] == "1"

setbuf(stdout, nil)   // unbuffered so log() flushes immediately when piped through tee
let logPath = NSHomeDirectory() + "/whoop-mac.log"
private let _initLog: Void = { FileManager.default.createFile(atPath: logPath, contents: nil) }()  // truncate at start
func log(_ s: String) {
  _ = _initLog
  let line = "[\(Date().description.prefix(19))] \(s)\n"
  print(line, terminator: "")
  if let h = FileHandle(forWritingAtPath: logPath) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
}

final class Collector: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var central: CBCentralManager!
  var whoop: CBPeripheral?
  var writeChar: CBCharacteristic?
  let acc = Accum()
  var seq: UInt8 = 1
  // tallies
  var hr: Int?, hrSource: String?, tempC: Double?, lastTs: UInt32?
  var imuFrames = 0, opticalFrames = 0, notifCount = 0
  var notifyChars: [CBCharacteristic] = []
  var retries = 0
  let stepCounter = StepCounter()

  func start() { central = CBCentralManager(delegate: self, queue: nil) }

  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    switch c.state {
    case .poweredOn: log("BLE on → scanning for WHOOP…"); c.scanForPeripherals(withServices: nil)
    case .unauthorized: log("❌ Bluetooth NOT authorized — grant Terminal in System Settings ▸ Privacy ▸ Bluetooth")
    default: log("BLE state: \(c.state.rawValue)")
    }
  }

  func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                      advertisementData: [String: Any], rssi: NSNumber) {
    let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
    guard name.uppercased().hasPrefix("WHOOP") else { return }
    log("found '\(name)' rssi \(rssi) → connecting"); c.stopScan()
    whoop = p; p.delegate = self; c.connect(p)
  }

  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
    log("connected → discovering custom service"); p.discoverServices([CUSTOM_SVC])
  }
  func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
    log("❌ connect failed: \(error?.localizedDescription ?? "?")")
  }
  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
    log("⚠️ disconnected (\(error?.localizedDescription ?? "clean")) → rescanning"); c.scanForPeripherals(withServices: nil)
  }

  func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
    guard let svc = p.services?.first(where: { $0.uuid == CUSTOM_SVC }) else {
      log("❌ custom service not found"); return }
    log("custom service found → discovering characteristics"); p.discoverCharacteristics(nil, for: svc)
  }

  func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
    for ch in svc.characteristics ?? [] {
      if ch.uuid == CH_WRITE { writeChar = ch }
      if [CH_NOTIFY, CH_N3, CH_N7].contains(ch.uuid) {
        notifyChars.append(ch)
        p.setNotifyValue(true, for: ch)          // ← subscribing to encrypted char triggers Just-Works bond
        log("subscribing \(ch.uuid)")
      }
    }
    // give the bond a moment, then enable streams
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.enableStreams() }
  }

  func write(cmd: UInt8, data: [UInt8]) {
    guard BLE_WRITE_ENABLED else {
      log("BLE lab writes disabled; set WHOOP_BLE_LAB_WRITE=1 only for an authorized lab run")
      return
    }
    guard let ch = writeChar, let p = whoop else { return }
    let frame = WhoopFrame.build(seq: seq, cmd: cmd, data: data); seq = seq &+ 1
    p.writeValue(Data(frame), for: ch, type: .withResponse)
  }
  var timersStarted = false
  func enableStreams() {
    guard BLE_WRITE_ENABLED else {
      log("BLE lab writes disabled; not sending stream-enable or temp-sync frames")
      return
    }
    log("writing enable frames (3,106,107,108,153)")
    write(cmd: 3, data: [1])                     // toggle realtime HR
    write(cmd: 106, data: [1, 1])                // IMU
    write(cmd: 107, data: [1, 1]); write(cmd: 108, data: [1, 1]); write(cmd: 153, data: [1, 1]) // optical
    syncTemp()
    if !timersStarted {
      timersStarted = true
      Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.syncTemp() }
      Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.report() }
    }
  }
  func syncTemp() {                              // get_data_range(34) → send_historical(22) → abort(20)
    write(cmd: 34, data: [])
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.write(cmd: 22, data: []) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.write(cmd: 20, data: []) }
  }

  func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
    if ch.isNotifying && error == nil { log("✓ BONDED — \(ch.uuid.uuidString.prefix(8)) notifying; (re)sending enable frames"); enableStreams() }
    else { log("notify-state \(ch.uuid.uuidString.prefix(8)) isNotifying=\(ch.isNotifying) err=\(error?.localizedDescription ?? "none")") }
  }
  func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
    if let e = error { log("⚠️ write err \(ch.uuid.uuidString.prefix(8)): \(e.localizedDescription)") }
  }
  func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
    if let e = error { log("⚠️ read err: \(e.localizedDescription)") }
    guard let d = ch.value else { return }
    notifCount += 1
    for frame in acc.feed([UInt8](d)) {
      guard let rec = WhoopDecode.decode(frame) else { continue }
      switch rec {
      case .realtimeHR(let h): if (40...200).contains(h) { hr = h; hrSource = "k2_candidate_hr" }
      case .k18(let t, let h, _, let ts): if t > 20 && t < 45 { tempC = t }; if (40...200).contains(h) { hr = h; hrSource = "k18_candidate_hr" }; lastTs = ts
      case .imu(let nc, let ax, let ay, let az, _, _):
        imuFrames += 1; stepCounter.feed(nc: nc, ax0: ax, ay0: ay, az0: az)
      case .optical: opticalFrames += 1
      default: break
      }
    }
  }

  func report() {
    log("notif=\(notifCount) hr=\(hr.map(String.init) ?? "-") temp=\(tempC.map { String(format: "%.2f", $0) } ?? "-") "
        + "imu=\(imuFrames) opt=\(opticalFrames) steps=\(stepCounter.steps)")
    // self-heal: if nothing is flowing, the bond hasn't completed → re-subscribe + re-enable so that
    // accepting the macOS pairing prompt mid-run recovers without a restart.
    if notifCount == 0 && retries < 20 {
      retries += 1
      log("↻ retry #\(retries) — if a 'WHOOP … pair' prompt is on the Mac, click Pair/Allow now")
      if let p = whoop { for ch in notifyChars { p.setNotifyValue(true, for: ch) } }
      enableStreams()
    }
    var json: [String: Any] = ["source": "mac_collector", "notif": notifCount,
      "imu_frames": imuFrames, "optical_frames": opticalFrames, "step_count": stepCounter.steps,
      "provenance": [
        "candidate_hr": hrSource ?? "unknown",
        "candidate_skin_temp": "candidate_enabled"
      ]]
    if let hr { json["candidate_hr"] = hr; json["hr_source"] = hrSource ?? "candidate_unknown" }
    if let tempC { json["candidate_skin_temp"] = tempC }
    if let lastTs { json["k18_ts"] = lastTs }
    push(json)
  }
  func push(_ json: [String: Any]) {
    guard CLOUD_WRITE_ENABLED else { return }
    guard let url = URL(string: FIREBASE), let body = try? JSONSerialization.data(withJSONObject: json) else { return }
    var req = URLRequest(url: url); req.httpMethod = "PUT"; req.httpBody = body
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    URLSession.shared.dataTask(with: req).resume()
  }
}

/// Minimal step counter placeholder (full Cole-Kripke-style peak detect lives in WhoopCore later);
/// here we just count IMU frames carrying motion. Real step algo = port of gateway processAccel (TODO M2b).
final class StepCounter {
  private(set) var steps = 0
  func feed(nc: Int, ax0: Double, ay0: Double, az0: Double) { /* placeholder; see export_golden aggregate */ }
}

log("WhoopMac collector starting — run from Terminal.app (Bluetooth TCC). Ctrl-C to stop.")
if !BLE_WRITE_ENABLED { log("BLE lab writes disabled; set WHOOP_BLE_LAB_WRITE=1 for an authorized lab run.") }
if !CLOUD_WRITE_ENABLED { log("Firebase cloud push disabled; set WHOOP_FIREBASE_LAB_WRITE=1 for lab-only RTDB writes.") }
let collector = Collector()
collector.start()
RunLoop.main.run()
