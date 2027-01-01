import CoreText
import Foundation
import NaturalLanguage

public struct Icon: Hashable, Sendable, Identifiable {
    public var name: String
    public let character: Character
    public let brand: Bool
    public var terms: [String] = []  // other names and search words
    public var id: String { brand ? "brand-\(name)" : name }
}

public struct IconCategory: Hashable, Sendable, Identifiable {
    public let label: String
    public let icons: Set<String>  // icon names
    public var id: String { label }
}

/// The icons on offer: fonts, categories and search.
public struct IconLibrary {
    public let icons: [Icon]
    public let fonts: [CTFontDescriptor]  // [Solid, Brands], also used as `TextStyle.fallbacks`
    public let categories: [IconCategory]
    public let search: IconSearch

    init(icons: [Icon], fonts: [CTFontDescriptor], categories: [IconCategory] = []) {
        self.icons = icons
        self.fonts = fonts
        self.categories = categories
        search = IconSearch(icons: icons)
    }

    public func icon(_ glyph: ComposedIcon.Glyph) -> Icon? {
        icons.first { String($0.character) == glyph.character && $0.brand == glyph.brand }
    }
}

public enum FontAwesome {
    static let base = "https://cdn.jsdelivr.net/npm/@fortawesome/fontawesome-free@7.3.1/"

    /// Free icons and their fonts, searchable by name only until `addingMetadata`.
    /// ponytail: Solid and Brands share one fallback cascade, so a codepoint in both renders as Solid.
    public static func load() async throws -> IconLibrary {
        let solid = icons(fromCSS: String(decoding: try await get("css/fontawesome.css"), as: UTF8.self), brand: false)
        let brands = icons(fromCSS: String(decoding: try await get("css/brands.css"), as: UTF8.self), brand: true)
        let fonts = [try descriptor(try await get("webfonts/fa-solid-900.woff2")), try descriptor(try await get("webfonts/fa-brands-400.woff2"))]
        return IconLibrary(icons: merged(solid) + merged(brands), fonts: fonts)
    }

    /// Adds Font Awesome's search words and categories. The metadata is 5 MB, mostly SVG, so only the words are cached.
    public static func addingMetadata(to library: IconLibrary) async throws -> IconLibrary {
        let words = try await cached("fa-7.3.1-words.json") {
            try JSONEncoder().encode(try words(fromMetadata: try await fetch(URL(string: base + "metadata/icon-families.json")!)))
        }
        let categories = categories(fromYAML: String(decoding: try await get("metadata/categories.yml"), as: UTF8.self))
        return IconLibrary(icons: adding(try JSONDecoder().decode([String: Words].self, from: words), to: library.icons),
                           fonts: library.fonts, categories: categories)
    }

    private static func get(_ path: String) async throws -> Data {
        try await cached("fa-7.3.1-" + path.replacingOccurrences(of: "/", with: "-")) { try await fetch(URL(string: base + path)!) }
    }

    static func icons(fromCSS css: String, brand: Bool) -> [Icon] {
        let re = try! NSRegularExpression(pattern: #"\.fa-([a-z0-9-]+) \{\s*--fa: "\\([0-9a-f]+) ?";"#)
        return re.matches(in: css, range: NSRange(css.startIndex..., in: css)).compactMap { m in
            guard let name = Range(m.range(at: 1), in: css), let hex = Range(m.range(at: 2), in: css),
                  let value = UInt32(css[hex], radix: 16), let scalar = Unicode.Scalar(value) else { return nil }
            return Icon(name: String(css[name]), character: Character(scalar), brand: brand)
        }
    }

    /// One icon per glyph; its other names become search terms.
    static func merged(_ icons: [Icon]) -> [Icon] {
        var out: [Icon] = [], index: [Character: Int] = [:]
        for icon in icons {
            if let i = index[icon.character] {
                if out[i].name != icon.name { out[i].terms.append(icon.name) }
            } else {
                index[icon.character] = out.count
                out.append(icon)
            }
        }
        return out
    }

    struct Words: Codable, Equatable { let name: String, terms: [String] }

    /// Canonical name and search words, keyed by codepoint in hex.
    static func words(fromMetadata data: Data) throws -> [String: Words] {
        struct Search: Decodable { let terms: [String]? }
        struct Entry: Decodable { let unicode: String, label: String, search: Search? }
        let entries = try JSONDecoder().decode([String: Entry].self, from: data)
        return Dictionary(entries.map { name, e in (e.unicode, Words(name: name, terms: [e.label.lowercased()] + (e.search?.terms ?? []))) },
                          uniquingKeysWith: { a, b in a.name < b.name ? a : b })
    }

    static func adding(_ words: [String: Words], to icons: [Icon]) -> [Icon] {
        icons.map { icon in
            guard let w = words[String(icon.character.unicodeScalars.first!.value, radix: 16)] else { return icon }
            var icon = icon
            icon.terms = ([icon.name] + icon.terms).filter { $0 != w.name } + w.terms
            icon.name = w.name
            return icon
        }
    }

    /// `key:` / `  icons:` / `    - name` / `  label: Text` blocks, which is all categories.yml contains.
    static func categories(fromYAML yaml: String) -> [IconCategory] {
        var out: [IconCategory] = [], names = Set<String>()
        for line in yaml.split(separator: "\n") {
            let value = { (prefix: String) in line.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: " '\"")) }
            if line.hasPrefix("    - ") {
                names.insert(value("    - "))
            } else if line.hasPrefix("  label: ") {
                out.append(IconCategory(label: value("  label: "), icons: names))
                names = []
            }
        }
        return out.sorted { $0.label < $1.label }
    }
}

/// Finds icons by name, then by search word, then by meaning: "keep for later" finds the bookmark.
/// Meaning comes from Apple's on-device English word embedding, so it works offline.
public actor IconSearch {
    /// Mean similarity (0...1) between the query's words and an icon's closest words.
    /// ponytail: tuned by eye; raise it if unrelated icons turn up
    static let threshold: Float = 0.5
    static let maxRelated = 48
    private static let stopWords: Set = ["a", "an", "and", "at", "by", "for", "from", "i", "in", "is", "it", "my", "of", "on", "or",
                                         "some", "something", "that", "the", "this", "thing", "things", "to", "with", "you", "your"]

    private let icons: [Icon]
    private let words: [[String]]  // per icon: its name and terms, split into words
    private let embed: (String) -> [Double]?
    private lazy var vectors: [String: [Float]] = {
        var out: [String: [Float]] = [:]
        for word in Set(words.joined()).subtracting(Self.stopWords) { out[word] = vector(word) }
        return out
    }()

    public init(icons: [Icon]) {
        let embedding = NLEmbedding.wordEmbedding(for: .english)
        self.init(icons: icons) { embedding?.vector(for: $0) }
    }

    init(icons: [Icon], embed: @escaping (String) -> [Double]?) {
        self.icons = icons
        self.embed = embed
        words = icons.map { Array(Set(([$0.name] + $0.terms).flatMap(Self.split))) }
    }

    public func results(for query: String) -> [Icon] {
        let tokens = Self.split(query)
        guard !tokens.isEmpty else { return icons }
        let name = tokens.joined(separator: "-")
        var literal: [(rank: Int, index: Int)] = [], rest: [Int] = []
        for (i, icon) in icons.enumerated() {
            if icon.name == name { literal.append((0, i)) }
            else if icon.name.hasPrefix(name) { literal.append((1, i)) }
            else if icon.name.contains(name) { literal.append((2, i)) }
            else if tokens.allSatisfy({ t in words[i].contains { $0.hasPrefix(t) } }) { literal.append((3, i)) }
            else { rest.append(i) }
        }
        literal.sort { ($0.rank, $0.index) < ($1.rank, $1.index) }

        let meaningful = tokens.filter { !Self.stopWords.contains($0) }
        guard !meaningful.isEmpty else { return literal.map { icons[$0.index] } }
        let similar = meaningful.map(similarities)
        var related: [(score: Float, index: Int)] = []
        for i in rest {
            let closest: [Float] = similar.map { s in words[i].compactMap { s[$0] }.max() ?? 0 }
            let score = closest.reduce(0, +) / Float(closest.count)
            if score >= Self.threshold { related.append((score, i)) }
        }
        related.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return literal.map { icons[$0.index] } + related.prefix(Self.maxRelated).map { icons[$0.index] }
    }

    /// Every known word's similarity to `token`; the word itself counts as 1 even without a vector.
    private func similarities(to token: String) -> [String: Float] {
        var out: [String: Float] = [:]
        if let v = vector(token) {
            out = vectors.mapValues { w in zip(v, w).reduce(Float(0)) { $0 + $1.0 * $1.1 } }
        }
        out[token] = 1
        return out
    }

    /// Unit length, so a dot product is the cosine.
    private func vector(_ word: String) -> [Float]? {
        guard let v = embed(word) else { return nil }
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? v.map { Float($0 / length) } : nil
    }

    static func split(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
