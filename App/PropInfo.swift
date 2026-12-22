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
    case 0x5010: return evText(Double(v) / 1000)
    case 0x5005: return whiteBalanceNames[v] ?? String(format: "0x%04X", v)
    case 0x500A: return focusModeNames[v] ?? String(format: "0x%04X", v)
    default: return "\(v)"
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
