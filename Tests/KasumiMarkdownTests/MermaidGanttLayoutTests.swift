import CoreGraphics
import Foundation
import Testing

@testable import KasumiMarkdown

@Test func ganttSecondScaleAlignsOverlappingSectionsAndKeepsLabelsSearchable() throws {
    let markdown = """
        ```mermaid

        gantt
            dateFormat X
            axisFormat %Ss
            section First
            Recording    :0, 5
            Decoding     :5, 8
            AI cleanup   :8, 12
            Paste        :12, 13
            section Second
            Recording    :5, 10
            Decoding     :10, 12
            AI cleanup   :12, 14
            Paste        :14, 15
        ```
        """
    let layout = DocumentTypesetter.layout(DocumentParser.parse(markdown), width: 360, style: Typography())
    let diagram = try #require(layout.text.attribute(.kasumiDiagram, at: 0, effectiveRange: nil) as? MermaidAttachment)
    #expect(layout.textMap.matches("AI cleanup").count == 2)
    #expect(diagram.semanticText.contains("First\nRecording"))
    #expect(diagram.semanticText.contains("Second\nRecording"))
    #expect(diagram.semanticText.contains("00s") && diagram.semanticText.contains("15s"))
    let bars = diagram.scene.commands.compactMap { command -> CGRect? in
        if case .roundRect(let rect, _, _, .some, _, _) = command { return rect }
        return nil
    }
    try #require(bars.count == 8)
    #expect(abs(bars[0].maxX - bars[4].minX) < 0.001)
    #expect(abs(bars[2].maxX - bars[6].minX) < 0.001)
    #expect(abs(bars[4].width - 5 * bars[7].width) < 0.001)
}

@Test func ganttMilestoneUsesMidpointAndClockAxis() throws {
    let scene = try MermaidTypesetter.layout(
        """
        ---
        title: Fallback
        ---
        gantt
        title Countdown
        dateFormat HH:mm
        axisFormat %H:%M
        tickInterval 1minute
        Check :milestone, 17:49, 2m
        Work :2m
        """, size: 14, fontFamily: "Helvetica", dark: true)
    let labels = scene.selectableLabels
    #expect(labels.first?.text == "Countdown")
    #expect(!labels.contains { $0.text == "Fallback" })
    let tick = try #require(labels.first { $0.text == "17:50" })
    let diamond = try #require(
        scene.commands.compactMap { command -> CGRect? in
            if case .path(let path, .some, _, _, _) = command { return path.boundingBoxOfPath }
            return nil
        }.first)
    #expect(abs(diamond.midX - tick.frame.midX) < 0.001)
    #expect(labels.last?.text == "17:53")
}

@Test func ganttSingleClockMilestoneShowsTimeInsteadOfEpochDate() throws {
    let scene = try MermaidTypesetter.layout(
        "gantt\ndateFormat HH:mm\nCheck :milestone, 17:49, 0d", size: 14, fontFamily: "Helvetica", dark: false)
    #expect(scene.selectableLabels.map(\.text) == ["Check", "17:49"])
}

@Test func ganttBoundsDenseTicksAndPreservesDiagnosticLines() {
    #expect(throws: MermaidError.tooLarge) {
        try MermaidTypesetter.layout(
            "gantt\ntickInterval 1millisecond\nA :2026-01-01, 1d",
            size: 14, fontFamily: "Helvetica", dark: false)
    }
    #expect(throws: MermaidError.syntax(line: 5)) {
        try MermaidTypesetter.layout(
            "\n%% chart\ngantt\n%% missing task\nA :after b, 1d",
            size: 14, fontFamily: "Helvetica", dark: false)
    }
}
