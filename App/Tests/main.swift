import Foundation

// Self-check for parsePropInfo against hand-built 0x9209 datasets. Run by build.sh.
func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }

func dataset(enumLists: Int) -> Data {
    var b: [UInt8] = le(UInt64(4))
    // 0xD221 Live View Status, UINT8, enum, current = 1
    b += le(UInt16(0xD221)) + le(UInt16(0x0002)) + [0, 1] + [0, 1] + [2]
    for _ in 0..<enumLists { b += le(UInt16(3)) + [0, 1, 2] }
    // 0xD218 Battery, INT8, range, current = -1 (0xFF "untaken")
    b += le(UInt16(0xD218)) + le(UInt16(0x0001)) + [0, 1] + [0, 0xFF] + [1] + [0xFF, 0x64, 1]
    // 0xD20D Shutter speed, UINT32, enum, current = 1/125
    b += le(UInt16(0xD20D)) + le(UInt16(0x0006)) + [0, 1] + le(UInt32(0)) + le(UInt32(0x0001_007D)) + [2]
    for _ in 0..<enumLists { b += le(UInt16(1)) + le(UInt32(0x0001_007D)) }
    // A string property, no form
    b += le(UInt16(0xD2FF)) + le(UInt16(0xFFFF)) + [0, 1] + [0] + [2] + le(UInt16(65)) + le(UInt16(66)) + [0]
    return Data(b)
}

for lists in [1, 2] {
    guard let p = parsePropInfo(dataset(enumLists: lists)) else { fatalError("parse failed, enumLists=\(lists)") }
    assert(p.count == 4)
    assert(p[0xD221]?.current == 1)
    assert(p[0xD218]?.current == -1)
    assert(p[0xD20D]?.current == 0x0001_007D)
}
assert(parsePropInfo(dataset(enumLists: 2).dropLast()) == nil, "truncated data must fail")
// DeviceInfo: version, vendor ext ID + version, desc "AB", functional mode, ops [0x1001, 0x9201], then more fields
var info: [UInt8] = le(UInt16(100)) + le(UInt32(0x11)) + le(UInt16(100)) + [3] + le(UInt16(65)) + le(UInt16(66)) + le(UInt16(0))
info += le(UInt16(0)) + le(UInt32(2)) + le(UInt16(0x1001)) + le(UInt16(0x9201)) + le(UInt32(0))
assert(supportedOperations(Data(info)) == [0x1001, 0x9201])
assert(supportedOperations(Data(info.prefix(20))) == nil, "truncated op list must fail")
print("PropInfo self-check passed")
