import KasumiMarkdown
import SwiftUI

struct MacExportSettings: View {
    @Binding var config: MacExportConfiguration
    let reader: RenderStyle

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $config.themeID) {
                    Text("Reader").tag(String?.none)
                    ForEach(DocumentThemePair.builtin) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Appearance", selection: $config.appearance) {
                    Text("Reader").tag(DocumentTheme.Appearance?.none)
                    Text("Light").tag(Optional(DocumentTheme.Appearance.light))
                    Text("Dark").tag(Optional(DocumentTheme.Appearance.dark))
                }
                Picker("Typography", selection: $config.typographyID) {
                    Text("Reader").tag(String?.none)
                    ForEach(TypographyPreset.builtin) { Text($0.name).tag(Optional($0.id)) }
                }
                ExportNumber(
                    "Font Size",
                    value: Binding(
                        get: { Double(config.resolvedStyle(reader).fontSize ?? 16) },
                        set: { config.fontSize = $0 }), range: 6...36, step: 0.5)
                Button("Reset Appearance") { config.resetAppearance() }
            }
            if config.format == .pdf { pageSettings } else { imageSettings }
            ExportSection(title: "Spacing") {
                let preset = config.typography(reader)
                ExportNumber(
                    "Line Spacing", value: spacing(\.lineSpacing), range: TypographySpacing.lineSpacingRange,
                    step: 0.05, unit: "×")
                Picker("Paragraphs", selection: spacing(\.paragraphStyle)) {
                    Text("Spaced").tag(TypographySpacing.ParagraphStyle.spaced)
                    Text("Indented").tag(TypographySpacing.ParagraphStyle.indented)
                }
                ExportNumber(
                    "Above Headings", value: spacing(\.headingSpaceBefore),
                    range: TypographySpacing.headingSpaceBeforeRange, step: 0.05, unit: "em")
                ExportNumber(
                    "Below Headings", value: spacing(\.headingSpaceAfter),
                    range: TypographySpacing.headingSpaceAfterRange, step: 0.05, unit: "em")
                Button("Use \(preset.name) Spacing") { config.spacing = nil }.disabled(config.spacing == nil)
            }
            ExportSection(title: "Code Blocks") {
                Toggle("Background", isOn: $config.codeBackground)
                Toggle("Language Captions", isOn: $config.codeCaptions)
                Toggle("Compact Padding", isOn: $config.compactCode)
            }
        }.formStyle(.grouped)
    }

    private func spacing<T>(_ key: WritableKeyPath<TypographySpacing, T>) -> Binding<T> {
        Binding(
            get: { (config.spacing ?? config.typography(reader).spacing)[keyPath: key] },
            set: { value in
                var edited = config.spacing ?? config.typography(reader).spacing
                edited[keyPath: key] = value
                config.spacing = edited
            })
    }

    private var pageSettings: some View {
        Section("Page Layout") {
            Picker("Paper Size", selection: $config.paper) {
                ForEach(PaperPreset.allCases) { Text(verbatim: $0.label).tag($0) }
            }
            Picker("Columns", selection: $config.columns) {
                Text("One").tag(1)
                Text("Two").tag(2)
            }.pickerStyle(.segmented)
            if config.columns == 2 {
                ExportNumber("Column Gap", value: $config.gap, range: 0...144)
            }
            Picker(
                "Margins",
                selection: Binding(
                    get: { MarginPreset.allCases.first { Double($0.points) == config.margin } },
                    set: { if let value = $0 { config.margin = value.points } }
                )
            ) {
                ForEach(MarginPreset.allCases) { Text($0.label).tag(Optional($0)) }
                if !MarginPreset.allCases.contains(where: { $0.points == config.margin }) {
                    Text("Custom").tag(MarginPreset?.none)
                }
            }
            ExportNumber("All Sides", value: $config.margin, range: 0...180)
            Toggle("Page Numbers", isOn: $config.pageNumbers)
        }
    }

    private var imageSettings: some View {
        Group {
            Section("Image") {
                ExportNumber("Layout Width", value: $config.width, range: 120...4096)
                Picker(
                    "Resolution",
                    selection: Binding(
                        get: { ReaderExportOptions.scales.contains(config.scale) ? config.scale : 0 },
                        set: { if $0 > 0 { config.scale = $0 } }
                    )
                ) {
                    ForEach(ReaderExportOptions.scales, id: \.self) { Text("\(Int($0))×").tag($0) }
                    if !ReaderExportOptions.scales.contains(config.scale) { Text("Custom").tag(0.0) }
                }
                ExportNumber(
                    "Scale", value: $config.scale, range: (1 / config.width)...(32768 / config.width), step: 0.1,
                    unit: "×")
                ExportNumber(
                    "Output Width",
                    value: Binding(
                        get: { ceil(config.width * config.scale) },
                        set: {
                            let scale = $0 / config.width
                            config.scale = ceil(scale * config.width) > $0 ? scale.nextDown : scale
                        }), range: 1...32768, unit: "px", integer: true)
                if config.format == .jpg {
                    ExportNumber("JPG Quality", value: $config.quality, range: 0...100, unit: "%", integer: true)
                    Slider(value: Binding(get: { config.quality }, set: { config.quality = $0.rounded() }), in: 0...100)
                    { Text("JPG Quality") }.labelsHidden()
                }
            }
            Section("Layout") {
                Picker("Content Width", selection: $config.measure) {
                    Text("Reader").tag(MacExportConfiguration.Measure.reader)
                    Text("Unlimited").tag(MacExportConfiguration.Measure.full)
                    Text("Custom").tag(MacExportConfiguration.Measure.custom)
                }
                if config.measure == .custom { ExportNumber("Maximum Width", value: $config.limit, range: 20...4096) }
                Picker("Padding", selection: $config.padding) {
                    Text("Reader").tag(MacExportConfiguration.Padding.reader)
                    Text("Uniform").tag(MacExportConfiguration.Padding.uniform)
                    Text("Individual").tag(MacExportConfiguration.Padding.individual)
                }
                if config.padding == .uniform {
                    ExportNumber("All Sides", value: $config.top, range: 0...1024)
                } else if config.padding == .individual {
                    ExportNumber("Top", value: $config.top, range: 0...1024)
                    ExportNumber("Bottom", value: $config.bottom, range: 0...1024)
                    ExportNumber("Left", value: $config.left, range: 0...1024)
                    ExportNumber("Right", value: $config.right, range: 0...1024)
                }
            }
        }
    }
}

private struct ExportSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @State private var expanded = false
    @State private var hovered = false

    var body: some View {
        Section {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack {
                    Text(title).fontWeight(.semibold)
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.bold())
                        .foregroundStyle(hovered ? .primary : .secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                // Extend the button into the grouped form's insets without enlarging the row.
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .padding(-10)

            if expanded { content }
        }
    }
}

struct InvalidExportField: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

private struct ExportNumber: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let integer: Bool
    @State private var draft: String?
    @FocusState private var focused: Bool

    init(
        _ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1,
        unit: String = "pt", integer: Bool = false
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.integer = integer
    }

    private var format: FloatingPointFormatStyle<Double> { .number.grouping(.never).precision(.fractionLength(0...4)) }
    private func parse(_ text: String) -> Double? {
        guard let number = try? Double(text, format: format, lenient: false), range.contains(number),
            !integer || number.rounded() == number
        else { return nil }
        return number
    }

    var body: some View {
        let invalid = draft.map { parse($0) == nil } ?? false
        LabeledContent(title) {
            HStack(spacing: 5) {
                TextField(
                    title,
                    text: Binding(
                        get: { draft ?? value.formatted(format) },
                        set: {
                            draft = $0
                            if let number = parse($0), $0 != value.formatted(format) { value = number }
                        })
                )
                .focused($focused)
                .onChange(of: value) {
                    if let draft, parse(draft) != value { self.draft = nil }
                }
                .onChange(of: focused) { if !focused { draft = nil } }
                .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
                .foregroundStyle(invalid ? Color.red : Color.primary)
                .frame(width: 72)
                Text(unit).foregroundStyle(.secondary).frame(width: 22)
                Stepper(
                    title,
                    value: Binding(
                        get: { value },
                        set: {
                            draft = nil
                            value = min(range.upperBound, max(range.lowerBound, ($0 * 10000).rounded() / 10000))
                        }), in: range, step: step
                ).labelsHidden()
            }
        }
        .help("\(range.lowerBound.formatted(format))–\(range.upperBound.formatted(format)) \(unit)")
        .preference(key: InvalidExportField.self, value: invalid)
    }
}
