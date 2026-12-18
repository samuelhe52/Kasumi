import KasumiMarkdown
import SwiftUI

struct ReaderExportSettings: View {
    @Binding var config: ExportConfiguration
    let reader: RenderStyle

    var body: some View {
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
            let size = Binding<Double>(
                get: { Double(config.resolvedStyle(reader).fontSize ?? 16) }, set: { config.fontSize = $0 })
            Stepper(value: size, in: 6...36, step: 0.5) {
                Text("Font Size: \(size.wrappedValue, format: .number.precision(.fractionLength(0...1))) pt")
            }
            .accessibilityIdentifier("export-font-size")
        }
        if config.format == .pdf { pageSettings } else { imageSettings }
        Section {
            NavigationLink("Advanced") { advanced }
        }
    }

    private var pageSettings: some View {
        Section("Page Layout") {
            Picker("Paper Size", selection: $config.paper) {
                ForEach(PaperPreset.allCases) { Text(verbatim: $0.label).tag($0) }
            }
            let margin = MarginPreset.allCases.first { $0.points == config.margin }
            Picker("Margins", selection: Binding(
                get: { margin }, set: { if let value = $0 { config.margin = value.points } }
            )) {
                ForEach(MarginPreset.allCases) { Text($0.label).tag(Optional($0)) }
                if margin == nil { Text("Custom").tag(MarginPreset?.none) }
            }
            ExportDimension("All Sides", value: $config.margin, range: 0...180)
            LabeledContent("Columns") {
                Picker("Columns", selection: $config.columns) {
                    Text("One").tag(1)
                    Text("Two").tag(2)
                }.pickerStyle(.segmented).frame(maxWidth: 150)
            }
            Toggle("Page Numbers", isOn: $config.pageNumbers)
        }
    }

    private var imageSettings: some View {
        Section {
            ExportDimension("Layout Width", value: Binding(
                get: { config.width },
                set: { width in
                    config.width = width
                    if config.outputWidth > 32768 { config.outputWidth = 32768 }
                }
            ), range: 120...4096)
                .accessibilityIdentifier("export-width")
            Picker("Resolution", selection: $config.scale) {
                ForEach(ExportConfiguration.scales, id: \.self) { Text("\(Int($0))×").tag($0) }
                if !ExportConfiguration.scales.contains(config.scale) { Text("Custom").tag(config.scale) }
            }
            ExportDimension("Output Width", value: $config.outputWidth, range: 1...32768, unit: "px")
            Picker("Padding", selection: $config.padding) {
                Text("Reader").tag(ExportConfiguration.Padding.reader)
                Text("Uniform").tag(ExportConfiguration.Padding.uniform)
            }
            if config.padding == .uniform {
                ExportDimension("All Sides", value: $config.top, range: 0...1024)
            }
            if config.format == .jpg {
                LabeledContent("JPG Quality") { Text("\(Int(config.quality))%") }
                Slider(value: $config.quality, in: 0...100, step: 1) { Text("JPG Quality") }
            }
        } header: {
            Text("Image")
        } footer: {
            Text("Layout width controls line breaks. Output width changes resolution. For very long documents, lower the resolution or choose PDF.")
        }
    }

    private var advanced: some View {
        Form {
            if config.format == .pdf && config.columns == 2 {
                Section { ExportDimension("Column Gap", value: $config.gap, range: 0...144) }
            }
            Section("Spacing") {
                let spacing = Binding(
                    get: { config.spacing ?? config.typography(reader).spacing }, set: { config.spacing = $0 })
                Stepper(value: spacing.lineSpacing, in: TypographySpacing.lineSpacingRange, step: 0.05) {
                    Text("Line Spacing: \(spacing.wrappedValue.lineSpacing, specifier: "%.2f")×")
                }
                Picker("Paragraphs", selection: spacing.paragraphStyle) {
                    Text("Spaced").tag(TypographySpacing.ParagraphStyle.spaced)
                    Text("Indented").tag(TypographySpacing.ParagraphStyle.indented)
                }
                Button("Use \(config.typography(reader).name) Spacing") { config.spacing = nil }
                    .disabled(config.spacing == nil)
            }
            Section("Code Blocks") {
                Toggle("Background", isOn: $config.codeBackground)
                Toggle("Language Captions", isOn: $config.codeCaptions)
                Toggle("Compact Padding", isOn: $config.compactCode)
            }
        }
        .softTopScrollEdge()
        .navigationTitle("Advanced")
    }
}

private struct ExportDimension: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Int>
    let unit: String
    @State private var editing = false
    @State private var input = ""

    init(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Int>, unit: String = "pt") {
        self.title = title
        _value = value
        self.range = range
        self.unit = unit
    }

    var body: some View {
        Button {
            input = ""
            editing = true
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text("\(Int(value)) \(unit)")
                Image(systemName: "pencil").accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .alert(title, isPresented: $editing) {
            TextField(String(Int(value)), text: $input).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { if let number = Int(input), range.contains(number) { value = Double(number) } }
                .disabled(Int(input).map(range.contains) != true)
        } message: {
            Text("\(range.lowerBound)–\(range.upperBound) \(unit)")
        }
    }
}
