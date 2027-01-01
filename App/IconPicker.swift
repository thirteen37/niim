import CoreText
import NiimKit
import SwiftUI

struct IconPicker: View {
    /// What the composer opens with; `editing` is the saved icon it will replace.
    private struct Draft: Hashable {
        var icon: ComposedIcon
        var editing: ComposedIcons.Entry?
    }

    let library: IconLibrary
    let composed: [ComposedIcons.Entry]
    @Binding var textFaces: [FontChoice: FontFaces]
    let insert: (Character) -> Void
    let save: (ComposedIcon, ComposedIcons.Entry?) -> Void
    let delete: (ComposedIcons.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Draft] = []

    var body: some View {
        NavigationStack(path: $path) {
            IconGrid(library: library, composed: composed) { icon in
                insert(icon.character)
                dismiss()
            } composedCell: { entry in
                Button {
                    insert(entry.character)
                    dismiss()
                } label: {
                    ComposedIconView(icon: entry.icon, fonts: library.fonts, textFaces: textFaces)
                        .frame(width: 36, height: 36).frame(width: 72, height: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Composed icon")
                .contextMenu {
                    Button("Edit…") { path = [Draft(icon: entry.icon, editing: entry)] }
                    Button("Delete", role: .destructive) { delete(entry) }
                }
            } menu: { icon in
                Button("Compose with This…") { compose(icon) }
            }
            .navigationTitle("Icons")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Compose…") { if let icon = library.icons.first(where: { $0.name == "star" }) ?? library.icons.first { compose(icon) } }
                }
            }
            .navigationDestination(for: Draft.self) { draft in
                ComposeView(library: library, textFaces: $textFaces, icon: draft.icon) { icon in
                    save(icon, draft.editing)
                    dismiss()
                }
            }
        }
        .frame(idealWidth: 560, idealHeight: 620)
    }

    private func compose(_ icon: Icon) {
        path = [Draft(icon: ComposedIcon(symbol: .init(.icon(.init(icon)))))]
    }
}

/// Searchable icons, by category, with the composed ones on top.
struct IconGrid<ComposedCell: View, Menu: View>: View {
    let library: IconLibrary
    var composed: [ComposedIcons.Entry] = []
    let pick: (Icon) -> Void
    @ViewBuilder let composedCell: (ComposedIcons.Entry) -> ComposedCell
    @ViewBuilder let menu: (Icon) -> Menu
    @State private var query = ""
    @State private var category: IconCategory?
    @State private var results: [Icon]?  // nil: not searching

    private let columns = [GridItem(.adaptive(minimum: 72))]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !composed.isEmpty, results == nil, category == nil {
                    Text("Composed").font(.headline)
                    LazyVGrid(columns: columns) { ForEach(composed) { composedCell($0) } }
                }
                if !library.categories.isEmpty {
                    Picker("Category", selection: $category) {
                        Text("All").tag(IconCategory?.none)
                        ForEach(library.categories) { Text($0.label).tag(Optional($0)) }
                    }
                    .fixedSize()
                }
                if shown.isEmpty { ContentUnavailableView.search(text: query) }
                LazyVGrid(columns: columns) { ForEach(shown) { cell($0) } }
            }
            .padding()
        }
        .searchable(text: $query, prompt: "Search by name or meaning")
        .task(id: query) {
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(120))  // let typing settle
            guard !Task.isCancelled else { return }
            let found = await library.search.results(for: query)
            if !Task.isCancelled { results = found }
        }
    }

    private var shown: [Icon] {
        let found = results ?? library.icons
        guard let category else { return found }
        return found.filter { category.icons.contains($0.name) }
    }

    private func cell(_ icon: Icon) -> some View {
        Button { pick(icon) } label: {
            VStack(spacing: 4) {
                Text(String(icon.character))
                    .font(Font(CTFontCreateWithFontDescriptor(library.fonts[icon.brand ? 1 : 0], 28, nil)))
                Text(icon.name).font(.caption2).lineLimit(1)
            }
            .frame(width: 72, height: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { menu(icon) }
    }
}

/// A composed icon drawn to fit, as it will print.
struct ComposedIconView: View {
    let icon: ComposedIcon
    let fonts: [CTFontDescriptor]
    let textFaces: [FontChoice: FontFaces]

    private struct Outline: Shape {
        let glyph: Path

        func path(in rect: CGRect) -> Path {
            let b = glyph.cgPath.boundingBoxOfPath, scale = min(rect.width / b.width, rect.height / b.height)
            return glyph.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .scaledBy(x: scale, y: -scale)  // glyphs are y-up
                .translatedBy(x: -b.midX, y: -b.midY))
        }
    }

    var body: some View {
        if let glyph = icon.path(fonts: fonts, text: textFaces) { Outline(glyph: Path(glyph)) } else { Color.clear }
    }
}

struct ComposeView: View {
    private static let containers = ["circle", "square", "hexagon", "octagon", "diamond", "shield", "heart", "cloud", "tag", "folder", "file",
                                     "bookmark", "house", "message", "jar", "location-pin", "droplet", "certificate"]

    let library: IconLibrary
    @Binding var textFaces: [FontChoice: FontFaces]
    @State var icon: ComposedIcon
    let done: (ComposedIcon) -> Void
    @State private var choosingContainer = false
    @State private var error: String?
    @FocusState private var typing: String?

    var body: some View {
        VStack(spacing: 0) {
            ComposedIconView(icon: icon, fonts: library.fonts, textFaces: textFaces)
                .foregroundStyle(.black)
                .frame(height: 110)
                .frame(maxWidth: .infinity)
                .padding(20)
                .background(.white)
            Divider()
            ScrollViewReader { proxy in
                Form {
                    if let error { Text(error).foregroundStyle(.red) }
                    Section("Symbol") { PartEditor(name: "symbol", part: $icon.symbol, library: library, typing: $typing) }
                    Section("Container") {
                        ScrollView(.horizontal) {
                            HStack {
                                containerButton(nil) { Text("None") }
                                ForEach(containerChoices) { choice in
                                    containerButton(.init(choice)) {
                                        Text(String(choice.character))
                                            .font(Font(CTFontCreateWithFontDescriptor(library.fonts[choice.brand ? 1 : 0], 20, nil)))
                                            .accessibilityLabel(choice.name)
                                    }
                                }
                                Button("Other…") { choosingContainer = true }.buttonStyle(ChipButton())
                            }
                            .padding(.vertical, 2)
                        }
                        if icon.container != nil { Toggle("Filled", isOn: $icon.filled) }
                    }
                    Section("Slash") { Toggle("Strike through", isOn: $icon.slash) }
                    Section("Badge") {
                        Toggle("Show badge", isOn: hasBadge)
                        if let current = icon.badge {
                            // Binding($icon.badge) crashes when the badge is turned off: these controls still read it on their way out
                            let badge = Binding { icon.badge ?? current } set: { if icon.badge != nil { icon.badge = $0 } }
                            PartEditor(name: "badge", part: badge.part, library: library, typing: $typing)
                            Picker("Position", selection: badge.position) {
                                ForEach(ComposedIcon.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            Toggle("Large", isOn: badge.large)
                        }
                    }
                }
                .formStyle(.grouped)
                .onKeyboardShown { withAnimation { proxy.scrollTo(typing, anchor: .center) } }
            }
        }
        .navigationTitle("Compose Icon")
        #if os(iOS)
        .interactiveDismissDisabled(typing != nil)  // or dragging down from the preview closes the sheet, not the keyboard, and loses the icon
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Insert") { done(icon) }.disabled(icon.path(fonts: library.fonts, text: textFaces) == nil)
            }
        }
        .task(id: icon.textFonts) {
            error = nil
            for font in icon.textFonts where textFaces[font] == nil {
                do { textFaces[font] = try await font.faces() } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
        .sheet(isPresented: $choosingContainer) { IconChooser(library: library) { icon.container = .init($0) } }
    }

    /// The usual containers, plus the current one if it came from Other….
    private var containerChoices: [Icon] {
        var out = Self.containers.compactMap { name in library.icons.first { $0.name == name && !$0.brand } }
        if let current = icon.container.flatMap(library.icon), !out.contains(where: { $0.id == current.id }) { out.append(current) }
        return out
    }

    private func containerButton(_ glyph: ComposedIcon.Glyph?, @ViewBuilder _ label: () -> some View) -> some View {
        Button { icon.container = glyph } label: { label().padding(.horizontal, 8) }
            .buttonStyle(ChipButton(on: icon.container == glyph))
            .accessibilityAddTraits(icon.container == glyph ? .isSelected : [])
    }

    private var hasBadge: Binding<Bool> {
        Binding {
            icon.badge != nil
        } set: { on in
            let plus = library.icons.first { $0.name == "circle-plus" } ?? library.icons.first
            icon.badge = on ? plus.map { .init(.init(.icon(.init($0)))) } : nil
        }
    }
}

/// An icon or short text, and its adjustments.
private struct PartEditor: View {
    private enum Kind: String, CaseIterable { case icon, text }

    let name: String
    @Binding var part: ComposedIcon.Part
    let library: IconLibrary
    let typing: FocusState<String?>.Binding  // the `name` of the part whose text has the keyboard
    @State private var choosing = false
    @State private var choosingFont = false

    var body: some View {
        Picker("Use", selection: kind) {
            ForEach(Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        .pickerStyle(.segmented)
        switch part.content {
        case .icon(let glyph):
            LabeledContent("Icon") {
                Button(library.icon(glyph)?.name ?? "Choose…") { choosing = true }.buttonStyle(TintedButton())
            }
            .sheet(isPresented: $choosing) { IconChooser(library: library) { part.content = .icon(.init($0)) } }
        case .text:
            TextField("Letters or numbers", text: text, prompt: Text("Up to \(ComposedIcon.maxText)"))
                .submitLabel(.done)
                .focused(typing, equals: name)
                .id(name)
            LabeledContent("Font") {
                HStack {
                    if part.font != nil { Button("Use Default") { part.font = nil }.buttonStyle(.borderless) }
                    Button(part.font?.family ?? "Default") { choosingFont = true }.buttonStyle(TintedButton()).lineLimit(1)
                }
            }
            .sheet(isPresented: $choosingFont) { FontPicker(choice: Binding { part.font ?? FontChoice(family: "") } set: { part.font = $0 }) }
        }
        DisclosureGroup("Adjust") {
            slider("Scale", $part.scale, 0.3...2, step: 0.05, label: "\(Int((part.scale * 100).rounded()))%")
            slider("Rotation", $part.rotation, -180...180, step: 15, label: "\(Int(part.rotation))°")
            slider("Horizontal", $part.x, -0.5...0.5, step: 0.05, label: "\(Int((part.x * 100).rounded()))%")
            slider("Vertical", $part.y, -0.5...0.5, step: 0.05, label: "\(Int((part.y * 100).rounded()))%")
            Button("Reset") { part = unadjusted }.disabled(part == unadjusted)
        }
    }

    private var unadjusted: ComposedIcon.Part {
        var out = ComposedIcon.Part(part.content)
        out.font = part.font
        return out
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, label: String) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step) { Text(title) }.labelsHidden()
                Text(label).monospacedDigit().frame(width: 48, alignment: .trailing)
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            if case .text = part.content { .text } else { .icon }
        } set: { new in
            switch (new, part.content) {
            case (.text, .icon): part.content = .text("1")
            case (.icon, .text): if let first = library.icons.first(where: { $0.name == "star" }) ?? library.icons.first { part.content = .icon(.init(first)) }
            default: break
            }
        }
    }

    private var text: Binding<String> {
        Binding {
            if case .text(let s) = part.content { s } else { "" }
        } set: { part.content = .text(String($0.prefix(ComposedIcon.maxText))) }
    }
}

/// Picks one icon for the composer.
private struct IconChooser: View {
    let library: IconLibrary
    let pick: (Icon) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            IconGrid(library: library) { icon in
                pick(icon)
                dismiss()
            } composedCell: { _ in EmptyView() } menu: { _ in EmptyView() }
                .navigationTitle("Choose Icon")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .frame(idealWidth: 520, idealHeight: 560)
    }
}

private extension ComposedIcon.Position {
    var label: String {
        switch self {
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .center: "Center"
        }
    }
}
