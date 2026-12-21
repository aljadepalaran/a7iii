import Foundation

/// One entry of SDIO_GetAllExtDevicePropInfo (0x9209). Only the current value is kept; extend when needed.
struct PropInfo {
    let code: UInt16
    let dataType: UInt16
    let isEnabled: UInt8
    let current: Int64   // integer types only; 0 for arrays/strings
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
        switch type {
        case 0x0001...0x000A:
            let size = intSize(UInt16(type))
            guard r.skip(size), let v = r.int(size, signed: type % 2 == 1) else { return nil }  // default, current
            current = v
            guard let form = r.int(1) else { return nil }
            if form == 1 { guard r.skip(size * 3) else { return nil } }  // min, max, step
            if form == 2 {
                for _ in 0..<enumLists {
                    guard let n = r.int(2), r.skip(Int(n) * size) else { return nil }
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
        out[UInt16(code)] = PropInfo(code: UInt16(code), dataType: UInt16(type), isEnabled: UInt8(enabled), current: current)
    }
    return r.atEnd ? out : nil
}

/// OperationsSupported from a PTP DeviceInfo dataset (GetDeviceInfo 0x1001). nil if malformed.
/// Sony lists SDIO_Connect (0x9201) only when USB Connection = PC Remote, which is how we tell it from MTP.
func supportedOperations(_ d: Data) -> Set<UInt16>? {
    var r = Reader(d)
    // StandardVersion, VendorExtensionID, VendorExtensionVersion, VendorExtensionDesc (PTP string), FunctionalMode
    guard r.skip(2 + 4 + 2), let chars = r.int(1), r.skip(Int(chars) * 2 + 2), let count = r.int(4) else { return nil }
    var ops = Set<UInt16>()
    for _ in 0..<count {
        guard let op = r.int(2) else { return nil }
        ops.insert(UInt16(op))
    }
    return ops
}

private func intSize(_ type: UInt16) -> Int { [1, 1, 2, 2, 4, 4, 8, 8, 16, 16][Int(type) - 1] }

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
