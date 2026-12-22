import Foundation

/// One entry of SDIO_GetAllExtDevicePropInfo (0x9209).
struct PropInfo {
    let code: UInt16
    let dataType: UInt16
    let isEnabled: UInt8  // 0 = invalid, 1 = can be changed, 2 = display only
    var current: Int64    // integer types only; 0 for arrays/strings
    let options: [Int64]  // values the camera accepts right now (lens, mode), in dial order; empty if it sent no list

    /// nil when the camera says the current value means nothing.
    var value: Int64? { isEnabled == 0 ? nil : current }
}

/// Orders a camera's value list the way +1 steps walk it: aperture and compensation up, shutter slow to fast.
/// ISO, white balance and the rest keep the camera's own order.
private func dialOrder(_ code: UInt16, _ values: [Int64]) -> [Int64] {
    func seconds(_ v: Int64) -> Double { v == 0 ? .infinity : Double(v >> 16) / Double(max(v & 0xFFFF, 1)) }  // 0 = BULB
    switch code {
    case 0x5007: return values.filter { $0 < 0xFFFD }.sorted()  // 0xFFFD and up: iris closed, nothing to display
    case 0x5010: return values.sorted()
    case 0xD20D: return values.filter { $0 != 0xFFFF_FFFF }.sorted { seconds($0) > seconds($1) }
    default: return values
    }
}

func evText(_ ev: Double) -> String {
    abs(ev) < 0.05 ? "0" : (ev < 0 ? "−" : "+") + String(format: "%.1f", abs(ev))
}

private let whiteBalanceNames: [Int64: String] = [
    0x0001: "Manual", 0x0002: "Auto", 0x0003: "One-push", 0x0004: "Daylight", 0x0005: "Fluorescent", 0x0006: "Incandescent",
    0x0007: "Flash", 0x8001: "Fluor. warm", 0x8002: "Fluor. cool", 0x8003: "Fluor. day", 0x8004: "Fluor. daylight",
    0x8010: "Cloudy", 0x8011: "Shade", 0x8012: "Color temp.", 0x8020: "Custom 1", 0x8021: "Custom 2", 0x8022: "Custom 3",
    0x8023: "Custom", 0x8030: "Underwater",
]
private let focusModeNames: [Int64: String] = [
    0x0001: "MF", 0x0002: "AF-S", 0x0003: "Macro", 0x8004: "AF-C", 0x8005: "AF-A", 0x8006: "DMF", 0x8007: "MF reverse",
    0x8008: "AF-D", 0x8009: "Preset",
]

/// Names for the read-only properties on the Live View screen (research/ptp2/05-07).
private let valueNames: [UInt16: [Int64: String]] = [
    0x5004: [0x01: "JPEG Light", 0x02: "JPEG Std", 0x03: "JPEG Fine", 0x04: "JPEG X.Fine", 0x10: "RAW", 0x11: "RAW+J Light",
             0x12: "RAW+J Std", 0x13: "RAW+J Fine", 0x14: "RAW+J X.Fine", 0x20: "RAW comp.", 0x23: "RAW comp.+J Fine"],
    0x500B: [0x0001: "Average", 0x0002: "Center", 0x0003: "Multi-spot", 0x0004: "Center spot", 0x8001: "Multi", 0x8002: "Center",
             0x8003: "Entire screen", 0x8004: "Spot", 0x8005: "Spot L", 0x8006: "Highlight"],
    0x500C: [0x0001: "Auto", 0x0002: "Off", 0x0003: "Fill", 0x0004: "Red-eye auto", 0x0005: "Red-eye fill", 0x0006: "External sync",
             0x8001: "Slow sync", 0x8003: "Rear sync", 0x8004: "Wireless", 0x8021: "HSS auto", 0x8022: "HSS fill", 0x8024: "HSS wireless",
             0x8031: "Slow, red-eye on", 0x8032: "Slow, red-eye off", 0x8041: "Slow wireless", 0x8042: "Rear wireless"],
    0x500E: [0x0001: "M", 0x0002: "P", 0x0003: "A", 0x0004: "S", 0x8000: "Auto", 0x8001: "Auto+", 0x0007: "Portrait",
             0x8011: "Sports", 0x8012: "Sunset", 0x8013: "Night scene", 0x8014: "Landscape", 0x8015: "Macro", 0x8016: "Hand-held twilight",
             0x8017: "Night portrait", 0x8018: "Anti motion blur", 0x8050: "Movie P", 0x8051: "Movie A", 0x8052: "Movie S",
             0x8053: "Movie M", 0x8054: "Movie Auto", 0x8059: "S&Q P", 0x805A: "S&Q A", 0x805B: "S&Q S", 0x805C: "S&Q M", 0x805D: "S&Q Auto",
             0x8084: "S&Q P", 0x8085: "S&Q A", 0x8086: "S&Q S", 0x8087: "S&Q M"],
    0x5013: [0x0001: "Single", 0x0002: "Cont. Hi", 0x8010: "Cont. Hi+", 0x8011: "Cont. Hi Live", 0x8012: "Cont. Lo", 0x8013: "Continuous",
             0x8014: "Speed priority", 0x8015: "Cont. Mid", 0x8016: "Cont. Mid Live", 0x8017: "Cont. Lo Live", 0x0003: "Timelapse",
             0x8003: "Timer 5 s", 0x8004: "Timer 10 s", 0x8005: "Timer 2 s", 0x8008: "Timer 10 s ×3", 0x8009: "Timer 10 s ×5",
             0x800C: "Timer 5 s ×3", 0x800D: "Timer 5 s ×5", 0x800E: "Timer 2 s ×3", 0x800F: "Timer 2 s ×5",
             0x8018: "WB bracket Lo", 0x8028: "WB bracket Hi", 0x8019: "DRO bracket Lo", 0x8029: "DRO bracket Hi"],
    0xD201: [0x01: "Off", 0x02: "DRO", 0x10: "DRO+", 0x11: "DRO Lv1", 0x12: "DRO Lv2", 0x13: "DRO Lv3", 0x14: "DRO Lv4", 0x15: "DRO Lv5",
             0x16: "DRO Lv6", 0x17: "DRO Lv7", 0x18: "DRO Lv8", 0x1F: "DRO Auto", 0x20: "HDR Auto", 0x21: "HDR 1 EV", 0x22: "HDR 2 EV",
             0x23: "HDR 3 EV", 0x24: "HDR 4 EV", 0x25: "HDR 5 EV", 0x26: "HDR 6 EV"],
    0xD203: [0x01: "L", 0x02: "M", 0x03: "S"],
    0xD211: [0x01: "3:2", 0x02: "16:9", 0x03: "4:3", 0x04: "1:1"],
    0xD213: [0x01: "Idle", 0x02: "Focused", 0x03: "Can't focus", 0x05: "Tracking", 0x06: "Focused", 0x07: "Can't focus",
             0x08: "Idle", 0x09: "Paused"],
    0xD217: [0x01: "Off", 0x02: "Locked"], 0xD21F: [0x01: "Off", 0x02: "Locked"], 0xD24E: [0x01: "Off", 0x02: "Locked"],
    0xD21B: [0x8000: "Off", 0x8001: "Toy", 0x8002: "Toy Cool", 0x8003: "Toy Warm", 0x8004: "Toy Green", 0x8005: "Toy Magenta",
             0x8010: "Pop Color", 0x8020: "Posterization B/W", 0x8021: "Posterization", 0x8030: "Retro", 0x8040: "Soft High-key",
             0x8050: "Partial Red", 0x8051: "Partial Green", 0x8052: "Partial Blue", 0x8053: "Partial Yellow", 0x8060: "High Contrast Mono",
             0x8070: "Soft Focus Lo", 0x8071: "Soft Focus Mid", 0x8072: "Soft Focus Hi", 0x8080: "HDR Painting Lo",
             0x8081: "HDR Painting Mid", 0x8082: "HDR Painting Hi", 0x8090: "Rich-tone Mono"],
    0xD21D: [0x00: "Off", 0x01: "Recording", 0x02: "Failed", 0x03: "Waiting"],
    0xD222: [0x01: "Computer", 0x10: "Camera", 0x11: "Computer + camera"],
    0xD22C: [0x0001: "Wide", 0x0002: "Zone", 0x0003: "Center", 0x0101: "Flexible S", 0x0102: "Flexible M", 0x0103: "Flexible L",
             0x0104: "Expand flex.", 0x0105: "Flexible", 0x0201: "Lock-on Wide", 0x0202: "Lock-on Zone", 0x0203: "Lock-on Center",
             0x0204: "Lock-on S", 0x0205: "Lock-on M", 0x0206: "Lock-on L", 0x0207: "Lock-on Expand", 0x0208: "Lock-on Flex."],
    0xD231: [0x01: "On", 0x02: "Off"],
    0xD248: [0x01: "OK", 0x02: "No card", 0x03: "Card error", 0x04: "Reading", 0x05: "Database error", 0x06: "Reading", 0x07: "Locked",
             0x08: "Needs format", 0x09: "Read-only"],
    0xD24F: [0x01: "Off", 0x02: "On"], 0xD250: [0x00: "Waiting", 0x01: "Shooting"],
]

/// Exposure bracketing packs shots into the high byte and EV step into the low byte, e.g. 0x8337 = 3 shots, 0.3 EV, continuous.
private func bracketText(_ v: Int64) -> String? {
    let shots: [Int64: String] = [0x83: "×3", 0x85: "×5", 0x87: "×7", 0x89: "×9", 0xC2: v & 8 == 0 ? "+" : "−"]
    let steps: [Int64: String] = [0x37: "0.3", 0x57: "0.5", 0x77: "0.7", 0x11: "1.0", 0x41: "1.3", 0x61: "1.5", 0x81: "1.7",
                                  0x21: "2.0", 0x51: "2.3", 0x71: "2.5", 0x91: "2.7", 0x31: "3.0"]
    // Bit 0 is continuous or single; bit 3 is the sign of a 2-shot bracket.
    guard let count = shots[v >> 8], let step = steps[(v >> 8 == 0xC2 ? v & 0xF7 : v & 0xFF) | 1] else { return nil }
    return "BRK \(step) \(count)"
}

/// A property value as the camera would show it.
func valueText(_ code: UInt16, _ v: Int64) -> String {
    switch code {
    case 0x5007:
        if v >= 0xFFFD || v <= 0 { return "--" }
        return v < 1000 ? String(format: "f/%.1f", Double(v) / 100) : "f/\(v / 100)"
    case 0xD20D:
        if v == 0 { return "BULB" }
        if v == 0xFFFF_FFFF { return "--" }
        let num = v >> 16, den = v & 0xFFFF
        return num == 1 ? "1/\(den)" : String(format: "%g\"", Double(num) / Double(max(den, 1)))
    case 0xD21E:
        let iso = v & 0xFFFFFF
        return (iso == 0xFFFFFF ? "Auto" : "\(iso)") + (v >> 24 == 0 ? "" : " NR")  // top byte: Multi Frame NR
    case 0x5010, 0xD200: return evText(Double(v) / 1000)
    case 0x5005: return whiteBalanceNames[v] ?? String(format: "0x%04X", v)
    case 0x500A: return focusModeNames[v] ?? String(format: "0x%04X", v)
    case 0xD20F: return v == 0 ? "<2500 K" : v == 0xFFFF ? ">9900 K" : "\(v) K"
    case 0xD210, 0xD21C:  // white balance shift, quarter steps around 0xC0
        guard 0x9C...0xE4 ~= v else { return "--" }
        let shift = Double(v - 0xC0) / 4, names = code == 0xD210 ? ("G", "M") : ("A", "B")
        return shift == 0 ? "0" : (shift > 0 ? names.0 : names.1) + String(format: "%g", abs(shift))
    case 0xD23F: return v == 0 ? "Off" : v <= 11 ? "PP\(v)" : "LUT \(v - 0x40)"
    case 0xD24A: return String(format: "%d:%02d:%02d", v / 3600, v / 60 % 60, v % 60)
    default:
        if code == 0x5013, let bracket = bracketText(v) { return bracket }
        guard let names = valueNames[code] else { return "\(v)" }
        return names[v] ?? String(format: "0x%02X", v)
    }
}

/// Parses the 0x9209 dataset. Returns nil if the layout doesn't consume the buffer exactly.
/// The PDF (p37) says enumerations carry two lists (Set, Get/Set); Sony's v2 example parser reads one.
/// We try two first and fall back to one, so whichever the firmware sends is detected.
func parsePropInfo(_ d: Data) -> [UInt16: PropInfo]? {
    parsePropInfo(d, enumLists: 2) ?? parsePropInfo(d, enumLists: 1)
}

private func parsePropInfo(_ d: Data, enumLists: Int) -> [UInt16: PropInfo]? {
    var r = Reader(d)
    guard let count = r.int(8) else { return nil }
    var out: [UInt16: PropInfo] = [:]
    for _ in 0..<count {
        guard let code = r.int(2), let type = r.int(2), r.skip(1), let enabled = r.int(1) else { return nil }
        var current: Int64 = 0
        var options: [Int64] = []
        switch type {
        case 0x0001...0x000A:
            let size = intSize(UInt16(type))
            guard r.skip(size), let v = r.int(size, signed: type % 2 == 1) else { return nil }  // default, current
            current = v
            guard let form = r.int(1) else { return nil }
            if form == 1 { guard r.skip(size * 3) else { return nil } }  // min, max, step
            if form == 2 {
                for _ in 0..<enumLists {
                    guard let n = r.int(2) else { return nil }
                    var values: [Int64] = []
                    for _ in 0..<n {
                        guard let v = r.int(size, signed: type % 2 == 1) else { return nil }
                        values.append(v)
                    }
                    if options.isEmpty { options = values }  // the Set list comes first; it can be empty
                }
            }
        case 0x4001...0x400A:  // arrays: UINT32 count + elements, for default then current
            let size = intSize(UInt16(type & 0xFF))
            for _ in 0..<2 { guard let n = r.int(4), r.skip(Int(n) * size) else { return nil } }
            guard r.skip(1) else { return nil }
        case 0xFFFF:  // PTP string: UINT8 char count + UTF-16 chars, for default then current
            for _ in 0..<2 { guard let n = r.int(1), r.skip(Int(n) * 2) else { return nil } }
            guard r.skip(1) else { return nil }
        default:
            return nil
        }
        out[UInt16(code)] = PropInfo(code: UInt16(code), dataType: UInt16(type), isEnabled: UInt8(enabled), current: current,
                                     options: dialOrder(UInt16(code), options))
    }
    return r.atEnd ? out : nil
}

/// OperationsSupported from a PTP DeviceInfo dataset (GetDeviceInfo 0x1001). nil if malformed.
/// Sony lists SDIO_Connect (0x9201) only when USB Connection = PC Remote, which is how we tell it from MTP.
func supportedOperations(_ d: Data) -> Set<UInt16>? {
    var r = Reader(d)
    // StandardVersion, VendorExtensionID, VendorExtensionVersion, VendorExtensionDesc (PTP string), FunctionalMode
    guard r.skip(2 + 4 + 2), let chars = r.int(1), r.skip(Int(chars) * 2 + 2) else { return nil }
    return r.codes()
}

func intSize(_ type: UInt16) -> Int { [1, 1, 2, 2, 4, 4, 8, 8, 16, 16][Int(type) - 1] }

/// Little-endian reader over Data.
struct Reader {
    let d: Data
    var pos: Int
    init(_ d: Data) { self.d = d; pos = d.startIndex }
    var atEnd: Bool { pos == d.endIndex }

    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, pos + n <= d.endIndex else { return false }
        pos += n
        return true
    }

    /// A PTP array of UINT16 codes: UINT32 count + elements.
    mutating func codes() -> Set<UInt16>? {
        guard let count = int(4) else { return nil }
        var out = Set<UInt16>()
        for _ in 0..<count {
            guard let code = int(2) else { return nil }
            out.insert(UInt16(code))
        }
        return out
    }

    /// Reads up to 8 bytes (16-byte values keep only the low 8 bytes).
    mutating func int(_ n: Int, signed: Bool = false) -> Int64? {
        guard pos + n <= d.endIndex else { return nil }
        var v: UInt64 = 0
        for i in 0..<min(n, 8) { v |= UInt64(d[pos + i]) << (8 * UInt64(i)) }
        pos += n
        if signed && n < 8 {
            let shift = UInt64(64 - 8 * n)
            return Int64(bitPattern: v << shift) >> Int64(shift)
        }
        return Int64(bitPattern: v)
    }
}
