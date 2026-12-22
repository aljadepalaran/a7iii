import Foundation

// Self-check for parsePropInfo against hand-built 0x9209 datasets. Run by build.sh.
func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }

func dataset(enumLists: Int) -> Data {
    var b: [UInt8] = le(UInt64(5))
    // 0xD221 Live View Status, UINT8, enum, current = 1
    b += le(UInt16(0xD221)) + le(UInt16(0x0002)) + [0, 1] + [0, 1] + [2]
    for _ in 0..<enumLists { b += le(UInt16(3)) + [0, 1, 2] }
    // 0xD218 Battery, INT8, range, current = -1 (0xFF "untaken")
    b += le(UInt16(0xD218)) + le(UInt16(0x0001)) + [0, 1] + [0, 0xFF] + [1] + [0xFF, 0x64, 1]
    // 0xD20D Shutter speed, UINT32, enum, current = 1/125
    b += le(UInt16(0xD20D)) + le(UInt16(0x0006)) + [0, 1] + le(UInt32(0)) + le(UInt32(0x0001_007D)) + [2]
    // First list empty when there are two, so the options must come from the second.
    if enumLists == 2 { b += le(UInt16(0)) }
    b += le(UInt16(4))
    for v: UInt32 in [0x0001_007D, 0x0001_1F40, 0, 0x000F_000A] { b += le(v) }
    // 0x5007 F-Number, UINT16, enum: an f/1.4 lens, plus "nothing to display"
    b += le(UInt16(0x5007)) + le(UInt16(0x0004)) + [0, 1] + le(UInt16(0)) + le(UInt16(140)) + [2]
    for _ in 0..<enumLists { b += le(UInt16(4)); for v: UInt16 in [0xFFFE, 160, 140, 1600] { b += le(v) } }
    // A string property, no form
    b += le(UInt16(0xD2FF)) + le(UInt16(0xFFFF)) + [0, 1] + [0] + [2] + le(UInt16(65)) + le(UInt16(66)) + [0]
    return Data(b)
}

for lists in [1, 2] {
    guard let p = parsePropInfo(dataset(enumLists: lists)) else { fatalError("parse failed, enumLists=\(lists)") }
    assert(p.count == 5)
    assert(p[0xD221]?.current == 1)
    assert(p[0xD218]?.current == -1)
    assert(p[0xD20D]?.current == 0x0001_007D)
    assert(p[0xD20D]?.options.map { valueText(0xD20D, $0) } == ["BULB", "1.5\"", "1/125", "1/8000"])
    assert(p[0x5007]?.options.map { valueText(0x5007, $0) } == ["f/1.4", "f/1.6", "f/16"])
}
assert(parsePropInfo(dataset(enumLists: 2).dropLast()) == nil, "truncated data must fail")
// DeviceInfo: version, vendor ext ID + version, desc "AB", functional mode, ops [0x1001, 0x9201], then more fields
var info: [UInt8] = le(UInt16(100)) + le(UInt32(0x11)) + le(UInt16(100)) + [3] + le(UInt16(65)) + le(UInt16(66)) + le(UInt16(0))
info += le(UInt16(0)) + le(UInt32(2)) + le(UInt16(0x1001)) + le(UInt16(0x9201)) + le(UInt32(0))
assert(supportedOperations(Data(info)) == [0x1001, 0x9201])
assert(supportedOperations(Data(info.prefix(20))) == nil, "truncated op list must fail")
assert(valueText(0xD21E, 0x00FF_FFFF) == "Auto" && valueText(0xD21E, 6400) == "6400")
assert(valueText(0x5010, -300) == "−0.3" && valueText(0x5010, 0) == "0")
assert([0x8337, 0x8510, 0xC23F, 0xC236, 0x8003, 0x0001].map { valueText(0x5013, $0) }
       == ["BRK 0.3 ×3", "BRK 1.0 ×5", "BRK 0.3 −", "BRK 0.3 +", "Timer 5 s", "Single"])
assert([0x9C, 0xBE, 0xC0, 0xE4, 0].map { valueText(0xD21C, $0) } == ["B9", "B0.5", "0", "A9", "--"])
assert(valueText(0xD23F, 0) == "Off" && valueText(0xD23F, 11) == "PP11" && valueText(0xD24A, 3725) == "1:02:05")
assert(valueText(0xD211, 1) == "3:2" && valueText(0xD211, 9) == "0x09")
print("PropInfo self-check passed")
