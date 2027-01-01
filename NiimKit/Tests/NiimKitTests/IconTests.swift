import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import NiimKit

// MARK: search

private let sample = [
    Icon(name: "bookmark", character: "a", brand: false, terms: ["keep", "save", "remember"]),
    Icon(name: "book", character: "b", brand: false, terms: ["read"]),
    Icon(name: "fish", character: "c", brand: false, terms: ["sea"]),
    Icon(name: "face-smile", character: "d", brand: false, terms: ["happy"]),
]

/// "store" points the same way as "keep", "later" close to "remember"; everything else is unrelated.
private func fakeVector(_ word: String) -> [Double]? {
    ["keep": [1, 0, 0], "store": [2, 0, 0], "remember": [0, 1, 0], "later": [0, 0.9, 0.3], "sea": [0, 0, 1]][word]
}

@Test func searchesByNameThenWordThenMeaning() async {
    let search = IconSearch(icons: sample, embed: fakeVector)
    #expect(await search.results(for: "").count == sample.count)
    #expect(await search.results(for: "book").map(\.name) == ["book", "bookmark"])  // the exact name first
    #expect(await search.results(for: "mark").map(\.name) == ["bookmark"])  // inside a name
    #expect(await search.results(for: "Face smile").map(\.name) == ["face-smile"])
    #expect(await search.results(for: "happ").map(\.name) == ["face-smile"])  // start of a search word
    #expect(await search.results(for: "store for later").map(\.name) == ["bookmark"])  // no word in common
    #expect(await search.results(for: "qwzx").isEmpty)
}

@Test func ignoresFillerInSearchWords() async {
    let icons = [Icon(name: "turn-to-dots", character: "a", brand: false, terms: [])]
    let search = IconSearch(icons: icons) { ["to": [1, 0], "later": [1, 0]][$0] }
    #expect(await search.results(for: "later").isEmpty)
}

@Test func findsIconsByMeaningWithApplesEmbedding() async {
    let search = IconSearch(icons: sample)
    #expect(await search.results(for: "ocean").map(\.name).contains("fish"))
}

@Test func mergesAliasesAndMetadata() throws {
    let icons = FontAwesome.merged([Icon(name: "home", character: "\u{F015}", brand: false), Icon(name: "house", character: "\u{F015}", brand: false)])
    #expect(icons == [Icon(name: "home", character: "\u{F015}", brand: false, terms: ["house"])])
    let json = #"{"house":{"unicode":"f015","label":"House","search":{"terms":["abode"]},"voted":false}}"#
    let words = try FontAwesome.words(fromMetadata: Data(json.utf8))
    #expect(FontAwesome.adding(words, to: icons) == [Icon(name: "house", character: "\u{F015}", brand: false, terms: ["home", "house", "abode"])])
}

@Test func parsesCategories() {
    let yaml = "toys:\n  icons:\n    - robot\n    - '8'\n  label: Toys + Games\nalert:\n  icons:\n    - bell\n  label: Alert\n"
    #expect(FontAwesome.categories(fromYAML: yaml) == [
        IconCategory(label: "Alert", icons: ["bell"]),
        IconCategory(label: "Toys + Games", icons: ["robot", "8"]),
    ])
}

// MARK: composing. Zapf Dingbats stands in for the icon font, so tests need no download.

private let dingbats = [CTFontDescriptorCreateWithNameAndSize("ZapfDingbatsITC" as CFString, 0)]
private let disc = ComposedIcon.Glyph(character: "●"), block = ComposedIcon.Glyph(character: "■")

private func part(_ text: String) -> ComposedIcon.Part { .init(.text(text)) }

private func draws(_ icon: ComposedIcon, at p: CGPoint) throws -> Bool {
    try #require(icon.path(fonts: dingbats)).contains(p)
}

@Test func cutsTheSymbolOutOfAFilledContainer() throws {
    var icon = ComposedIcon(symbol: .init(.icon(block)))
    icon.container = disc
    let middle = CGPoint(x: 500, y: 375), edge = CGPoint(x: 30, y: 375)
    #expect(try !draws(icon, at: middle) && draws(icon, at: edge))
    icon.filled = false
    #expect(try draws(icon, at: middle) && draws(icon, at: edge))
    #expect(try !draws(icon, at: CGPoint(x: 110, y: 375)))  // clear between outline and symbol
}

@Test func textIsCentredByItsInk() throws {
    let shell = try #require(ComposedIcon(symbol: .init(.icon(block))).path(fonts: dingbats)), room = shell.boundingBoxOfPath
    func cutout(_ text: String) throws -> CGRect {
        var icon = ComposedIcon(symbol: part(text))
        icon.container = block
        return shell.subtracting(try #require(icon.path(fonts: dingbats))).boundingBoxOfPath
    }
    let (one, zero, l) = (try cutout("1"), try cutout("0"), try cutout("L"))
    #expect(one.midX < room.midX - 15 && l.midX > room.midX + 15)  // towards the 1's flag, and the L's foot
    #expect(abs(zero.midX - room.midX) < 8)
    for b in [one, zero, l] { #expect(room.insetBy(dx: 60, dy: 60).contains(b)) }
}

@Test func smallSymbolsStaySmall() throws {
    let shell = try #require(ComposedIcon(symbol: .init(.icon(block))).path(fonts: dingbats)), room = shell.boundingBoxOfPath
    func cutout(_ text: String) throws -> CGRect {
        var icon = ComposedIcon(symbol: part(text))
        icon.container = block
        return shell.subtracting(try #require(icon.path(fonts: dingbats))).boundingBoxOfPath
    }
    let letter = try cutout("x")
    for text in [".", ",", "-", "'"] {
        let b = try cutout(text)
        #expect(b.height < letter.height * 0.7 && b.width < letter.width * 0.8, "\(text)")
        #expect(abs(b.midX - room.midX) < 20 && abs(b.midY - room.midY) < 20, "\(text)")
        let bare = try #require(ComposedIcon(symbol: part(text)).path(fonts: dingbats)).boundingBoxOfPath
        #expect(bare.height < ComposedIcon.em * 0.7, "\(text)")  // without a container too
    }
}

@Test func outlinedContainersStayClearOfTheSymbol() throws {
    var icon = ComposedIcon(symbol: .init(.icon(block)))
    icon.container = block
    icon.filled = false
    #expect(try draws(icon, at: CGPoint(x: 35, y: 375)) && !draws(icon, at: CGPoint(x: 100, y: 375)) && draws(icon, at: CGPoint(x: 150, y: 375)))
}

@Test func symbolGoesInAContainersLargeHole() throws {
    var icon = ComposedIcon(symbol: .init(.icon(block)))
    icon.container = ComposedIcon.Glyph(character: "❑")  // hollow, like the label on Font Awesome's jar
    icon.filled = false
    #expect(try draws(icon, at: CGPoint(x: 450, y: 420)))
}

@Test func slashCutsAGapEitherSide() throws {
    var icon = ComposedIcon(symbol: .init(.icon(block)))
    icon.slash = true
    let b = try #require(icon.path(fonts: dingbats)).boundingBoxOfPath
    #expect(try draws(icon, at: CGPoint(x: b.midX, y: b.midY)))
    #expect(try !draws(icon, at: CGPoint(x: b.midX + 50, y: b.midY + 50)))
    #expect(try draws(icon, at: CGPoint(x: b.midX + 200, y: b.midY + 200)))
}

@Test(arguments: ComposedIcon.Position.allCases)
func badgeSitsInItsPlace(_ position: ComposedIcon.Position) throws {
    var icon = ComposedIcon(symbol: .init(.icon(block)))
    let plain = try #require(icon.path(fonts: dingbats)).boundingBoxOfPath
    var badge = ComposedIcon.Badge(.init(.icon(disc)))
    badge.position = position
    icon.badge = badge
    let b = try #require(icon.path(fonts: dingbats)).boundingBoxOfPath
    #expect((b.width > plain.width * 1.02 || b.height < plain.height * 1.02) && b.height <= ComposedIcon.em + 1)
    if position == .center { #expect(abs(b.width - plain.width) < 1) }
}

@Test func adjustmentsMoveScaleAndRotate() throws {
    let plain = try #require(ComposedIcon(symbol: part("I")).path(fonts: [])).boundingBoxOfPath
    var turned = part("I")
    turned.rotation = 90
    let b = try #require(ComposedIcon(symbol: turned).path(fonts: [])).boundingBoxOfPath
    #expect(abs(b.width - plain.height) < 2 && abs(b.height - plain.width) < 2)
    var small = part("I")
    small.scale = 0.5
    #expect(abs(try #require(ComposedIcon(symbol: small).path(fonts: [])).boundingBoxOfPath.height - plain.height / 2) < 2)
}

@Test func textUsesItsFontOnceLoaded() throws {
    let courier = FontChoice(family: "Courier New")
    let plain = ComposedIcon(symbol: part("I"))
    var icon = plain
    icon.symbol.font = courier
    #expect(icon.textFonts == [courier] && plain.textFonts.isEmpty)
    #expect(icon.path(fonts: []) == plain.path(fonts: []))  // not loaded yet
    let b = try #require(icon.path(fonts: [], text: [courier: .system(family: courier.family)])).boundingBoxOfPath
    #expect(b.width > 2 * (try #require(plain.path(fonts: [])).boundingBoxOfPath.width))  // Courier's I has wide serifs
}

@Test func iconsSavedWithoutAFontStillLoad() throws {
    let json = #"{"entries":[{"codepoint":983040,"deleted":false,"icon":{"filled":true,"slash":false,"symbol":{"content":{"text":{"_0":"A1"}},"rotation":0,"scale":1,"x":0,"y":0}}}]}"#
    #expect(try JSONDecoder().decode(ComposedIcons.self, from: Data(json.utf8)).saved.map(\.icon) == [ComposedIcon(symbol: part("A1"))])
}

@Test func measuresOpenings() {
    let square = CGPath(rect: CGRect(x: 0, y: 0, width: 1000, height: 1000), transform: nil)
    let wide = ComposedIcon.opening(in: square, aspect: 2)
    #expect(abs(wide.width - 1000) < 30 && abs(wide.height - 500) < 30 && abs(wide.midY - 500) < 30)
    let circle = ComposedIcon.opening(in: CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 1000, height: 1000), transform: nil), aspect: 1)
    #expect(abs(circle.width - 707) < 40 && abs(circle.midX - 500) < 20)
}

@Test func nothingToDraw() {
    #expect(ComposedIcon(symbol: part("")).path(fonts: dingbats) == nil)
    #expect(ComposedIcon(symbol: part(" ")).path(fonts: dingbats) == nil)
    #expect(ComposedIcons().font(fonts: dingbats) == nil)

    var icon = ComposedIcon(symbol: .init(.icon(block)))  // cuts its whole container away
    icon.container = block
    icon.symbol.scale = 2
    icon.slash = true
    icon.badge = .init(.init(.icon(disc)))
    #expect(icon.path(fonts: dingbats) == nil)
}

@Test func composedIconsBecomeGlyphs() throws {
    var icons = ComposedIcons()
    var ring = ComposedIcon(symbol: part("A1"))
    ring.container = disc
    let first = icons.add(ComposedIcon(symbol: part("I"))), second = icons.add(ring)
    #expect(first != second && icons.add(ring) == second)

    let font = CTFontCreateWithFontDescriptor(try #require(icons.font(fonts: dingbats)), 1000, nil)
    #expect(CTFontGetUnitsPerEm(font) == 1000 && CTFontGetAscent(font) == 875)
    for (character, icon) in [(first, ComposedIcon(symbol: part("I"))), (second, ring)] {
        let utf16 = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        #expect(CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count))
        let drawn = try #require(CTFontCreatePathForGlyph(font, glyphs[0], nil)).boundingBoxOfPath
        let wanted = try #require(icon.path(fonts: dingbats)).boundingBoxOfPath.offsetBy(dx: FontFile.margin, dy: 0)
        #expect(abs(drawn.minX - wanted.minX) < 2 && abs(drawn.maxX - wanted.maxX) < 2)
        #expect(abs(drawn.minY - wanted.minY) < 2 && abs(drawn.maxY - wanted.maxY) < 2)
    }
}

@Test func composedIconPrintsWithItsHole() throws {
    var icons = ComposedIcons(), icon = ComposedIcon(symbol: .init(.icon(block)))
    icon.container = disc
    let character = icons.add(icon)
    let style = TextStyle(fallbacks: [try #require(icons.font(fonts: dingbats))])
    let bmp = Bitmap.label([String(character)], spec: LabelSpec(lengthMm: 30, widthMm: 15), orientation: .landscape, style: style)
    let xs = (0..<bmp.width).filter { x in (0..<bmp.height).contains { bmp[x, $0] } }
    let ys = (0..<bmp.height).filter { y in (0..<bmp.width).contains { bmp[$0, y] } }
    let (left, right, top, bottom) = (try #require(xs.min()), try #require(xs.max()), try #require(ys.min()), try #require(ys.max()))
    #expect(bottom - top > 40)
    #expect(!bmp[(left + right) / 2, (top + bottom) / 2] && bmp[left + 3, (top + bottom) / 2])
}

@Test func deletedIconsPrintUntilPurged() throws {
    var icons = ComposedIcons()
    _ = icons.add(ComposedIcon(symbol: part("A")))
    _ = icons.add(ComposedIcon(symbol: part("B")))
    #expect(icons.saved.map(\.icon.symbol.content) == [.text("B"), .text("A")])
    icons.delete(icons.saved[0])
    #expect(icons.saved.count == 1)
    let restored = try JSONDecoder().decode(ComposedIcons.self, from: JSONEncoder().encode(icons))
    #expect(restored == icons && restored != restored.purged && restored.purged.saved == icons.saved)
}
