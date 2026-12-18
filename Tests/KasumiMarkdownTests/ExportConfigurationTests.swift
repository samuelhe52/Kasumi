import Foundation
import KasumiMarkdown
import Testing

@Test func exportPresetsRoundTripAndResolveAgainstReader() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reader = RenderStyle(theme: DocumentThemePair.builtin[0].dark, fontSize: 22)
    let hyper = try #require(ExportPreset.builtins(for: .pdf).first { $0.id == "hyper" })
    let draft = ExportDraft(presetID: hyper.id, configuration: hyper.configuration)
    ExportLibrary(saved: [hyper], recent: ["pdf": draft]).store(in: defaults)
    let stored = ExportLibrary.load(from: defaults)
    #expect(stored.saved == [hyper])
    #expect(stored.recent["pdf"] == draft)
    let pdf = hyper.configuration.pdfOptions(title: "Title")
    let style = hyper.configuration.resolvedStyle(reader)
    #expect(pdf.columnCount == 2 && pdf.fontSize == 9 && !pdf.pageNumbers)
    #expect(style.theme.appearance == .light)
    #expect(style.preset.spacing.lineSpacing == 1.25)
    #expect(style.codeBlockStyle.caption == nil)

    var jpg = try #require(ExportPreset.builtins(for: .jpg).last?.configuration)
    #expect(jpg.width * jpg.scale == 1080)
    #expect(jpg.imageOptions.jpegQuality == 0.9)
    jpg.resetAppearance()
    let image = jpg.resolvedStyle(reader)
    #expect(image.theme == reader.theme && image.fontSize == 22)
    #expect(image.insets.top == 24 && image.insets.right == 24)
}

@Test func exactOutputWidthDoesNotReflowOrRoundUpAnExtraPixel() {
    var image = ExportConfiguration(format: .png)
    image.width = 200
    image.outputWidth = 220
    #expect(image.width == 200)
    #expect(ceil(image.width * image.imageOptions.scale) == 220)
    image.outputWidth = 32768
    #expect(ceil(image.width * image.imageOptions.scale) == 32768)
}

@Test func unreadableExportPresetDoesNotEraseOtherPresets() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preset = ExportPreset(id: "sample", name: "Notes", configuration: .init(format: .png))
    let library = ExportLibrary(saved: [preset], format: .png)
    let data = try JSONEncoder().encode(library)
    var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let saved = try #require(raw["saved"] as? [Any])
    raw["saved"] = saved + [["id": "incomplete"]]
    let damaged = try JSONSerialization.data(withJSONObject: raw)
    defaults.set(damaged, forKey: ExportLibrary.key)
    let recovered = ExportLibrary.load(from: defaults)
    #expect(recovered.saved == [preset])
    #expect(recovered.format == .png)
    recovered.store(in: defaults)
    #expect(defaults.data(forKey: ExportLibrary.key + ".unreadable") == damaged)
}
