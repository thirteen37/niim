import CoreGraphics
import CoreText
import Foundation

/// An icon built from others: a symbol, optionally inside a container, struck through, and badged.
public struct ComposedIcon: Codable, Hashable, Sendable {
    /// An icon font glyph.
    public struct Glyph: Codable, Hashable, Sendable {
        public var character: String
        public var brand: Bool

        public init(character: String, brand: Bool = false) {
            self.character = character
            self.brand = brand
        }

        public init(_ icon: Icon) { self.init(character: String(icon.character), brand: icon.brand) }
    }

    public enum Content: Codable, Hashable, Sendable {
        case icon(Glyph)
        case text(String)
    }

    /// A glyph or short text, adjusted from where it would sit by default.
    public struct Part: Codable, Hashable, Sendable {
        public var content: Content
        public var scale = 1.0
        public var rotation = 0.0  // degrees clockwise
        public var x = 0.0, y = 0.0  // right and up, as a fraction of the space the part was given
        public var font: FontChoice?  // for text; nil is the bold system font

        public init(_ content: Content) { self.content = content }
    }

    public enum Position: String, Codable, CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight, center
    }

    public struct Badge: Codable, Hashable, Sendable {
        public var part: Part
        public var position = Position.bottomRight
        public var large = false

        public init(_ part: Part) { self.part = part }
    }

    public static let maxText = 3

    public var symbol: Part
    public var container: Glyph?
    public var filled = true  // solid container with the symbol cut out, or an outline around it
    public var slash = false
    public var badge: Badge?

    public init(symbol: Part) { self.symbol = symbol }

    /// The fonts its text needs.
    public var textFonts: Set<FontChoice> {
        Set([symbol, badge?.part].compactMap { part in
            if let part, case .text = part.content { part.font } else { nil }
        })
    }
}

// MARK: - Drawing

extension ComposedIcon {
    /// Font units; the em box spans -125...875 around the baseline, like Font Awesome's.
    static let em: CGFloat = 1000, descent: CGFloat = 125
    private static let line: CGFloat = 70, gap: CGFloat = 50  // outline width, and the clear space around slashes and badges

    /// The outline to print, y up, standing on the em box. Nil when there is nothing to draw.
    /// `text` holds the faces loaded for `textFonts`; text in any other font is drawn in the default one.
    public func path(fonts: [CTFontDescriptor], text: [FontChoice: FontFaces] = [:]) -> CGPath? {
        let face = { (part: Part) in part.font.flatMap { text[$0] }.map { $0.descriptor(bold: true, italic: false) } }
        let full = CGRect(x: 0, y: 0, width: Self.em, height: Self.em)
        guard var art = Self.outline(symbol.content, fonts: fonts, face: face(symbol)) else { return nil }

        let frame = Self.frame(art, symbol.content, face: face(symbol))
        if let container, let shell = Self.outline(.icon(container), fonts: fonts).map({ Self.fillingLargeHoles(Self.fit($0, in: full)) }) {
            let edge = Self.stroke(shell, 2 * Self.line)
            let inside = shell.subtracting(filled ? edge : Self.stroke(shell, 2 * (Self.line + Self.gap)))
            let opening = Self.opening(in: inside, aspect: frame.width / frame.height)
            art = Self.place(art, symbol, frame, in: opening)
            art = filled ? shell.subtracting(art) : shell.intersection(edge).union(art)
        } else {
            art = Self.place(art, symbol, frame, in: full)
        }

        guard !art.boundingBoxOfPath.isNull else { return nil }  // the symbol cut the whole container away
        if slash {
            let b = art.boundingBoxOfPath, side = max(b.width, b.height) / 2
            let bar = CGMutablePath()
            bar.move(to: CGPoint(x: b.midX - side, y: b.midY + side))
            bar.addLine(to: CGPoint(x: b.midX + side, y: b.midY - side))
            art = art.subtracting(Self.stroke(bar, Self.line * 1.3 + 2 * Self.gap)).union(Self.stroke(bar, Self.line * 1.3))
        }

        if let badge, let mark = Self.outline(badge.part.content, fonts: fonts, face: face(badge.part)) {
            let b = art.boundingBoxOfPath, side = Self.em * (badge.large ? 0.6 : 0.45), inset = side * 0.3
            let center = switch badge.position {
            case .topLeft: CGPoint(x: b.minX + inset, y: b.maxY - inset)
            case .topRight: CGPoint(x: b.maxX - inset, y: b.maxY - inset)
            case .bottomLeft: CGPoint(x: b.minX + inset, y: b.minY + inset)
            case .bottomRight: CGPoint(x: b.maxX - inset, y: b.minY + inset)
            case .center: CGPoint(x: b.midX, y: b.midY)
            }
            let placed = Self.place(mark, badge.part, Self.frame(mark, badge.part.content, face: face(badge.part)),
                                    in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
            art = art.subtracting(placed.union(Self.stroke(placed, 2 * Self.gap))).union(placed)
        }

        let b = art.boundingBoxOfPath
        guard !b.isNull, b.width > 0, b.height > 0 else { return nil }
        let scale = min(1, Self.em / b.height)  // badges may stick out; keep to the em box so lines don't grow
        var t = CGAffineTransform(translationX: 0, y: Self.em / 2 - Self.descent).scaledBy(x: scale, y: scale).translatedBy(x: -b.minX, y: -b.midY)
        return art.copy(using: &t)
    }

    private static func textFont(_ face: CTFontDescriptor?) -> CTFont? {
        face.map { CTFontCreateWithFontDescriptor($0, em, nil) } ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, em, nil)
    }

    /// The glyph or text at its natural proportions, as non-overlapping contours.
    private static func outline(_ content: Content, fonts: [CTFontDescriptor], face: CTFontDescriptor? = nil) -> CGPath? {
        let string: String, font: CTFont
        switch content {
        case .icon(let g):
            guard let desc = fonts.indices.contains(g.brand ? 1 : 0) ? fonts[g.brand ? 1 : 0] : nil else { return nil }
            (string, font) = (g.character, CTFontCreateWithFontDescriptor(desc, em, nil))
        case .text(let s):
            guard let bold = textFont(face) else { return nil }
            (string, font) = (String(s.prefix(maxText)), bold)
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.init(kCTFontAttributeName as String): font]))
        let out = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let runFont = attrs[kCTFontAttributeName as String] as! CTFont  // may be a fallback, e.g. for CJK
            for (glyph, p) in zip(glyphs, positions) {
                if let path = CTFontCreatePathForGlyph(runFont, glyph, nil) { out.addPath(path, transform: CGAffineTransform(translationX: p.x, y: p.y)) }
            }
        }
        let b = out.boundingBoxOfPath
        return b.isNull || b.width <= 0 || b.height <= 0 ? nil : out.normalized()
    }

    private static func fit(_ path: CGPath, in box: CGRect) -> CGPath { place(path, nil, in: box) }

    /// Without holes big enough to be where a symbol belongs, like the label on a jar. Small ones, like a tag's, stay.
    private static func fillingLargeHoles(_ path: CGPath) -> CGPath {
        let b = path.boundingBoxOfPath
        let around = CGPath(rect: b.insetBy(dx: -10, dy: -10), transform: nil).subtracting(path).componentsSeparated()
        return around.reduce(path) { out, part in
            let hole = part.boundingBoxOfPath
            return b.contains(hole) && hole.width * hole.height > b.width * b.height / 10 ? out.union(part) : out
        }
    }

    /// Centred in `box` by its `frame` or else its bounds, at the largest size that fits, then adjusted by `part`.
    private static func place(_ path: CGPath, _ part: Part?, _ frame: CGRect? = nil, in box: CGRect) -> CGPath {
        let b = frame ?? path.boundingBoxOfPath
        let scale = min(box.width / b.width, box.height / b.height) * (part?.scale ?? 1)
        var t = CGAffineTransform(translationX: box.midX + (part?.x ?? 0) * box.width, y: box.midY + (part?.y ?? 0) * box.height)
            .rotated(by: -(part?.rotation ?? 0) * .pi / 180)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -b.midX, y: -b.midY)
        return path.copy(using: &t) ?? path
    }

    /// What to centre: a drawing's bounds, widened for text so its middle is nearer the bulk of the ink.
    /// By its bounds alone a 1 looks too far right; by its ink alone an L does.
    /// Also at least as tall as a small letter, so that dashes, commas and periods aren't blown up.
    static func frame(_ path: CGPath, _ content: Content, face: CTFontDescriptor?) -> CGRect {
        let b = path.boundingBoxOfPath, n = 128
        guard case .text = content, let ink = raster(path, cell: CGSize(width: b.width / CGFloat(n), height: b.height / CGFloat(n)), width: n, height: n) else { return b }
        var total = 0.0, moment = 0.0
        for (i, v) in ink.enumerated() {
            total += Double(v)
            moment += Double(v) * (Double(i % n) + 0.5)
        }
        guard total > 0 else { return b }
        let shift = (moment / total / Double(n) - 0.5) * b.width / 2  // halfway to the ink's centre: all the way overdoes L and J
        let letter = textFont(face).map(CTFontGetXHeight) ?? 0  // not the cap height: lowercase and old-style digits would shrink
        return CGRect(x: shift < 0 ? b.minX + 2 * shift : b.minX, y: b.minY, width: b.width + 2 * abs(shift), height: b.height)
            .insetBy(dx: 0, dy: min(0, (b.height - letter) / 2))
    }

    /// How much of each cell a shape covers, 0...255, from the bottom left of its bounds; the top row comes first.
    private static func raster(_ shape: CGPath, cell: CGSize, width: Int, height: Int) -> [UInt8]? {
        let b = shape.boundingBoxOfPath
        var cells = [UInt8](repeating: 0, count: width * height)
        let drawn = cells.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.scaleBy(x: 1 / cell.width, y: 1 / cell.height)
            ctx.translateBy(x: -b.minX, y: -b.minY)
            ctx.addPath(shape)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fillPath()
            return true
        }
        return drawn ? cells : nil
    }

    private static func stroke(_ path: CGPath, _ width: CGFloat) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4).normalized()
    }

    /// The largest rectangle of `aspect` (width / height) inside a shape, as near its middle as possible.
    /// Found as the largest square in a raster whose cells have that aspect.
    static func opening(in shape: CGPath, aspect: CGFloat) -> CGRect {
        let b = shape.boundingBoxOfPath
        guard !b.isNull, b.width > 0, b.height > 0 else { return CGRect(x: em / 4, y: em / 4, width: em / 2, height: em / 2) }
        let cell = max(b.width / aspect, b.height) / 96  // cells are cell * aspect wide and cell high
        let (w, h) = (max(1, Int(b.width / (cell * aspect))), max(1, Int(b.height / cell)))
        guard let data = raster(shape, cell: CGSize(width: cell * aspect, height: cell), width: w, height: h) else { return b }

        var above = [Int](repeating: 0, count: w), best = (side: 0, offCentre: CGFloat.infinity, rect: b)
        for y in 0..<h {  // y up; the buffer's row 0 is the top
            var row = [Int](repeating: 0, count: w)
            for x in 0..<w where data[(h - 1 - y) * w + x] > 250 {
                row[x] = x == 0 || y == 0 ? 1 : min(above[x], above[x - 1], row[x - 1]) + 1  // side of the largest square ending here
                let side = row[x]
                guard side >= best.side else { continue }
                let rect = CGRect(x: b.minX + CGFloat(x + 1 - side) * cell * aspect, y: b.minY + CGFloat(y + 1 - side) * cell,
                                  width: CGFloat(side) * cell * aspect, height: CGFloat(side) * cell)
                let off = hypot(rect.midX - b.midX, rect.midY - b.midY)
                if side > best.side || off < best.offCentre { best = (side, off, rect) }
            }
            above = row
        }
        return best.rect
    }
}

// MARK: - Saved icons

/// The user's composed icons. Each gets its own private-use character, drawn by a font generated from all of them,
/// so they can sit in text, wrap and resize like any other icon.
public struct ComposedIcons: Codable, Equatable, Sendable {
    public struct Entry: Codable, Hashable, Identifiable, Sendable {
        let codepoint: UInt32
        public let icon: ComposedIcon
        var deleted = false
        public var id: UInt32 { codepoint }
        public var character: Character { Character(Unicode.Scalar(codepoint)!) }
    }

    static let first: UInt32 = 0xF0000  // plane 15, clear of Font Awesome's private-use block

    private var entries: [Entry] = []

    public init() {}

    /// Newest first, without deleted ones.
    public var saved: [Entry] { entries.filter { !$0.deleted }.reversed() }

    /// Saves an icon, or finds the same one saved before, and returns its character.
    public mutating func add(_ icon: ComposedIcon) -> Character {
        if let i = entries.firstIndex(where: { $0.icon == icon }) {
            entries[i].deleted = false
            return entries[i].character
        }
        let entry = Entry(codepoint: (entries.map(\.codepoint).max() ?? Self.first - 1) + 1, icon: icon)
        entries.append(entry)
        return entry.character
    }

    /// Takes an icon off the list. Its character still prints, since a label may be using it, until `purged`.
    public mutating func delete(_ entry: Entry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i].deleted = true }
    }

    /// Without the deleted icons, for a launch with no label text yet.
    public var purged: ComposedIcons {
        var out = self
        out.entries.removeAll(where: \.deleted)
        return out
    }

    /// The fonts the icons' text needs.
    public var textFonts: Set<FontChoice> { entries.reduce(into: []) { $0.formUnion($1.icon.textFonts) } }

    /// A font with every icon, for `TextStyle.fallbacks`. Nil when there are none.
    public func font(fonts: [CTFontDescriptor], text: [FontChoice: FontFaces] = [:]) -> CTFontDescriptor? {
        let glyphs = entries.compactMap { e in e.icon.path(fonts: fonts, text: text).map { (e.codepoint, $0) } }
        return glyphs.isEmpty ? nil : try? descriptor(FontFile.data(glyphs: glyphs))
    }
}
