import CoreGraphics
import Foundation

/// Writes a minimal TrueType font: straight-edged outlines and a Unicode map.
/// Curves are flattened to within half a unit of 1000, far finer than a printer dot.
enum FontFile {
    static let margin: CGFloat = 30  // space either side of a glyph

    /// `glyphs`: codepoint and y-up outline (non-overlapping contours, left edge at 0, ComposedIcon.em units), in codepoint order.
    static func data(glyphs: [(codepoint: UInt32, path: CGPath)]) -> Data {
        let (em, descent) = (Int(ComposedIcon.em), Int(ComposedIcon.descent))
        var glyf = Data(), loca = u32(0), hmtx = i16(em) + i16(0)
        loca += u32(0)  // glyph 0, .notdef, is empty
        var bounds = (minX: 0, minY: 0, maxX: 0, maxY: 0), maxPoints = 0, maxContours = 0, maxAdvance = em

        for (_, path) in glyphs {
            let contours = contours(path)
            let points = contours.joined()
            let (minX, maxX) = (points.map(\.x).min() ?? 0, points.map(\.x).max() ?? 0)
            let (minY, maxY) = (points.map(\.y).min() ?? 0, points.map(\.y).max() ?? 0)
            if !contours.isEmpty {
                glyf += i16(contours.count) + i16(minX) + i16(minY) + i16(maxX) + i16(maxY)
                var end = -1
                for c in contours { end += c.count; glyf += i16(end) }
                glyf += i16(0)  // no instructions
                glyf += Data(repeating: 1, count: points.count)  // every point on the curve, with 16-bit deltas
                for axis in [\Point.x, \Point.y] {
                    var last = 0
                    for p in points { glyf += i16(p[keyPath: axis] - last); last = p[keyPath: axis] }
                }
                glyf += Data(count: -glyf.count & 3)
            }
            loca += u32(UInt32(glyf.count))
            let advance = maxX + Int(margin)
            hmtx += i16(advance) + i16(minX)
            bounds = (min(bounds.minX, minX), min(bounds.minY, minY), max(bounds.maxX, maxX), max(bounds.maxY, maxY))
            (maxPoints, maxContours, maxAdvance) = (max(maxPoints, points.count), max(maxContours, contours.count), max(maxAdvance, advance))
        }

        let count = glyphs.count + 1
        let box = i16(bounds.minX) + i16(bounds.minY) + i16(bounds.maxX) + i16(bounds.maxY)
        var head = u32(0x10000) + u32(0x10000) + u32(0) + u32(0x5F0F_3CF5)
        head += i16(3) + i16(em) + Data(count: 16) + box + i16(0) + i16(8) + i16(2) + i16(1) + i16(0)
        var hhea = u32(0x10000) + i16(em - descent) + i16(-descent) + i16(0) + i16(maxAdvance)
        hhea += i16(0) + i16(0) + i16(bounds.maxX) + i16(1) + Data(count: 14) + i16(count)
        var maxp = u32(0x10000) + i16(count) + i16(maxPoints) + i16(maxContours)
        maxp += i16(0) + i16(0) + i16(1) + Data(count: 16)
        var os2 = i16(4) + i16(em) + i16(400) + i16(5) + Data(count: 24) + Data(count: 10) + Data(count: 16)
        os2 += Data("NIIM".utf8) + i16(0x40) + i16(0xFFFF) + i16(0xFFFF)
        os2 += i16(em - descent) + i16(-descent) + i16(0) + i16(em - descent) + i16(descent) + Data(count: 18)
        var cmap = i16(0) + i16(1) + i16(3) + i16(10) + u32(12)
        cmap += i16(12) + i16(0) + u32(UInt32(16 + 12 * glyphs.count)) + u32(0) + u32(UInt32(glyphs.count))
        for (i, g) in glyphs.enumerated() { cmap += u32(g.codepoint) + u32(g.codepoint) + u32(UInt32(i + 1)) }

        return file([("OS/2", os2), ("cmap", cmap), ("glyf", glyf), ("head", head), ("hhea", hhea), ("hmtx", hmtx),
                     ("loca", loca), ("maxp", maxp), ("name", names()), ("post", u32(0x30000) + Data(count: 28))])
    }

    private struct Point: Equatable { var x: Int, y: Int }

    private static func contours(_ path: CGPath) -> [[Point]] {
        var out: [[Point]] = []
        path.flattened(threshold: 0.5).applyWithBlock { e in
            let type = e.pointee.type
            guard type == .moveToPoint || type == .addLineToPoint else { return }
            let p = Point(x: Int((e.pointee.points[0].x + margin).rounded()), y: Int(e.pointee.points[0].y.rounded()))
            if type == .moveToPoint { out.append([p]) } else if out.last?.last != p { out[out.count - 1].append(p) }
        }
        return out.map { $0.count > 1 && $0.first == $0.last ? $0.dropLast() : $0 }.filter { $0.count > 2 }
    }

    /// The PostScript name is new each time, so CoreText never serves glyphs cached from an earlier version.
    private static func names() -> Data {
        let id = UUID().uuidString
        let records = [(1, "NIIM Icons"), (2, "Regular"), (3, id), (4, "NIIM Icons"), (6, "NIIMIcons-" + id)]
        var table = i16(0) + i16(records.count) + i16(6 + 12 * records.count), strings = Data()
        for (nameID, value) in records {
            let utf16 = value.utf16.reduce(Data()) { $0 + i16(Int($1)) }
            table += i16(3) + i16(1) + i16(0x409) + i16(nameID) + i16(utf16.count) + i16(strings.count)
            strings += utf16
        }
        return table + strings
    }

    /// Table directory, 4-byte aligned tables and checksums. `tables` must be sorted by tag.
    private static func file(_ tables: [(tag: String, data: Data)]) -> Data {
        let power = Int(log2(Double(tables.count))), range = 16 << power
        var directory = u32(0x10000) + i16(tables.count) + i16(range) + i16(power) + i16(tables.count * 16 - range), body = Data()
        let start = 12 + 16 * tables.count
        var head = 0
        for (tag, data) in tables {
            if tag == "head" { head = start + body.count }
            directory += Data(tag.utf8) + u32(checksum(data)) + u32(UInt32(start + body.count)) + u32(UInt32(data.count))
            body += data + Data(count: -data.count & 3)
        }
        var out = directory + body
        out.replaceSubrange(head + 8..<head + 12, with: u32(0xB1B0_AFBA &- checksum(out)))
        return out
    }

    private static func checksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        for (i, byte) in data.enumerated() { sum &+= UInt32(byte) << UInt32(24 - 8 * (i & 3)) }
        return sum
    }

    /// Big-endian, signed or unsigned.
    private static func i16(_ v: Int) -> Data { Data([UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]) }
    private static func u32(_ v: UInt32) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }) }
}
