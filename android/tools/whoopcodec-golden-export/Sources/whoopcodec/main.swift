import Foundation
import WhoopCore

// Golden-vector exporter for the BLE codec. Runs the REAL Swift WhoopFrame / WhoopDecode / Accum on the
// real captured frames (read from the WhoopCore test fixture) plus deterministic build/crc/accum cases,
// and emits {input, expected output} JSON. The Kotlin port must reproduce these byte-exact / value-exact.
// Run:  swift run whoopcodec > codec.json

func hexToBytes(_ h: String) -> [UInt8] { WhoopFrame.bytes(h) }
func bytesToHex(_ b: [UInt8]) -> String { WhoopFrame.hex(b) }

// ---- decode the real captured frames (read fixture, re-run real WhoopDecode) ----
let fixtureURL = URL(fileURLWithPath: "../whoop-app/WhoopCore/Tests/WhoopCoreTests/Fixtures/decode_golden.json")
let fixtureJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
let frames = fixtureJSON["frames"] as! [String: Any]

func recordJSON(_ r: WhoopRecord?) -> [String: Any] {
  guard let r = r else { return ["kind": "nil"] }
  switch r {
  case .realtimeHR(let hr): return ["kind": "realtimeHR", "hr": hr]
  case .k18(let t, let hr, let resp, let ts): return ["kind": "k18", "tempC": t, "hr": hr, "resp": resp, "ts": Int(ts)]
  case .imu(let nc, let ax, let ay, let az, let gc, let gx):
    return ["kind": "imu", "nc": nc, "ax0": ax, "ay0": ay, "az0": az, "gyroCount": gc, "gx0": gx]
  case .optical(let s): return ["kind": "optical", "samples": s.map { Int($0) }]
  case .dataRange(let head, let wm): return ["kind": "dataRange", "head": Int(head), "watermark": Int(wm)]
  case .other(let pt, let k, let len): return ["kind": "other", "pt": pt, "k": k, "len": len]
  }
}

var decodeCases = [[String: Any]]()
for (name, raw) in frames {
  let f = raw as! [String: Any]
  let hex = f["hex"] as! String
  let bytes = hexToBytes(hex)
  var c: [String: Any] = ["name": name, "hex": hex, "expected": recordJSON(WhoopDecode.decode(bytes))]
  if name == "k21" {                                  // IMU batch peak/mean is part of the codec too
    let b = WhoopDecode.imuBatch(bytes)
    c["imuBatch"] = ["peak": b.peak, "mean": b.mean, "peakMag": WhoopDecode.imuPeakMag(bytes)]
  }
  decodeCases.append(c)
}

// a hand-built short k2 (reads past frame -> nil) and an empty frame
var shortK2 = [UInt8](repeating: 0, count: 12); shortK2[0] = 0xaa; shortK2[1] = 0x01; shortK2[8] = 40
decodeCases.append(["name": "short_k2_nil", "hex": bytesToHex(shortK2), "expected": recordJSON(WhoopDecode.decode(shortK2))])
decodeCases.append(["name": "empty_nil", "hex": "", "expected": recordJSON(WhoopDecode.decode([]))])

// ---- frame BUILD cases (byte-exact: header crc16-modbus + payload crc32) ----
func buildCase(_ seq: UInt8, _ cmd: UInt8, _ data: [UInt8]) -> [String: Any] {
  ["seq": Int(seq), "cmd": Int(cmd), "data": data.map { Int($0) },
   "hex": bytesToHex(WhoopFrame.build(seq: seq, cmd: cmd, data: data))]
}
let buildCases: [[String: Any]] = [
  buildCase(0x02, 19, [0x01,0x2f,0x98,0,0,0,0,0,0,0,0,0x01,0x00]),   // haptic (known: aa0114...e5ad)
  buildCase(0x01, 34, []),                                            // getDataRange (known: aa0108...b335)
  buildCase(0x00, 19, [0x01,0x2f,0x98,0,0,0,0,0,0,0,0,0x01,0x00]),   // buzz seq 0
  buildCase(0x07, 14, [0x01]),                                        // enable firmware events (DoubleTap)
  buildCase(0x05, 10, [0x78,0x56,0x34,0x12]),                         // setClock-shaped (4 data bytes)
  buildCase(0x00, 66, Array(0..<21).map { UInt8($0) }),              // alarm-shaped (21 data bytes, needs pad)
  buildCase(0xFF, 29, []),                                            // reboot, seq wrap edge
  buildCase(0x10, 98, [0x01,0x02,0x03]),                              // 3 data bytes -> pad to 4
]

// ---- raw CRC known-answers (authoritative from real Swift) ----
func crcCase(_ name: String, _ b: [UInt8]) -> [String: Any] {
  ["name": name, "input": b.map { Int($0) },
   "crc16modbus": Int(WhoopFrame.crc16modbus(b)), "crc32": Int(WhoopFrame.crc32(b))]
}
let crcCases: [[String: Any]] = [
  crcCase("check_123456789", Array("123456789".utf8)),               // standard: crc16=0x4B37, crc32=0xCBF43926
  crcCase("empty", []),
  crcCase("single_aa", [0xAA]),
  crcCase("bytes_00_ff_10", [0x00, 0xFF, 0x10]),
]

// ---- Accum reassembly cases ----
let k2 = hexToBytes(frames["k2"].flatMap { ($0 as? [String: Any])?["hex"] as? String } ?? "")
let type36 = hexToBytes(frames["type36"].flatMap { ($0 as? [String: Any])?["hex"] as? String } ?? "")
let noise: [UInt8] = [0xaa,0x02,0x04,0x00,0,0,0,0, 0xaa,0x01,0xff,0xff,0,0,0,0]  // bad version + impossible len

func accumCase(_ name: String, _ chunks: [[UInt8]]) -> [String: Any] {
  let acc = Accum()
  var out = [[UInt8]]()
  for ch in chunks { out.append(contentsOf: acc.feed(ch)) }
  return ["name": name, "chunks": chunks.map { bytesToHex($0) }, "expected": out.map { bytesToHex($0) }]
}
let accumCases: [[String: Any]] = [
  accumCase("split_single", [Array(k2[0..<5]), Array(k2[5...])]),     // one frame in two chunks -> [k2]
  accumCase("noise_then_frame", [noise + k2]),                        // skip garbage -> [k2]
  accumCase("two_in_one_chunk", [k2 + type36]),                       // -> [k2, type36]
  accumCase("partial_only", [Array(k2[0..<5])]),                      // -> []
  accumCase("frame_then_partial_next", [k2 + Array(type36[0..<6]), Array(type36[6...])]),  // -> [k2, type36]
]

let out: [String: Any] = [
  "tolerance": 1e-9,
  "decode_cases": decodeCases,
  "build_cases": buildCases,
  "crc_cases": crcCases,
  "accum_cases": accumCases,
]
let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
