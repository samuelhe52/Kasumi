#if os(iOS)
import KasumiMarkdown
@testable import KasumiMarkdownUI
import SwiftUI
import Testing
import UIKit

@MainActor @Suite(.serialized) struct MarkdownReaderUIKitTests {
    @Test func firstLayoutPreservesFocusedHostField() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let field = UITextField(frame: CGRect(x: 16, y: 30, width: 250, height: 44))
        host.view.addSubview(field)
        try #require(field.becomeFirstResponder())
        #expect(field.isFirstResponder)

        let reader = MarkdownReaderView(frame: CGRect(x: 0, y: 80, width: 320, height: 350))
        var installed = false
        reader.onPositionChange = { _, _ in installed = true }
        host.view.addSubview(reader)
        reader.setDocument(MarkdownDocument(markdown: "A document that opens next to a host search field."))
        try #require(await eventually { installed })
        #expect(field.isFirstResponder)
    }

    @Test func readerCrossfadesAppearanceButNotWidthChanges() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: CGRect(x: 0, y: 0, width: 320, height: 350))
        host.view.addSubview(reader)
        reader.codeBlockControl = { _ in
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "test-reader-control"
            return button
        }
        reader.setDocument(MarkdownDocument(markdown: "```swift\nlet sample = 42\n```"))
        try #require(await eventually { control(in: reader) != nil })

        var installedPage = try #require(control(in: reader)?.superview)
        var hasOverlay: Bool?
        defer { reader.onPositionChange = nil }
        reader.onPositionChange = { _, _ in
            guard let page = control(in: reader)?.superview, page !== installedPage,
                let container = page.superview
            else { return }
            installedPage = page
            hasOverlay = container.subviews.contains { $0 !== page }
        }

        reader.frame.size.width = 260
        try #require(await eventually { hasOverlay != nil })
        #expect(installedPage.bounds.width == 260)
        #expect(hasOverlay == false)

        hasOverlay = nil
        reader.style.fontSize = 22
        try #require(await eventually { hasOverlay != nil })
        #expect(hasOverlay == !UIAccessibility.isReduceMotionEnabled)
    }

    @available(iOS 16, *)
    @Test(arguments: [false, true]) func findDismissalRestoresOnlyUnclaimedFocus(hostClaimsFocus: Bool) async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let field = UITextField(frame: CGRect(x: 16, y: 30, width: 250, height: 44))
        let reader = MarkdownReaderView(frame: CGRect(x: 0, y: 80, width: 320, height: 350))
        host.view.addSubview(field)
        host.view.addSubview(reader)
        reader.setDocument(MarkdownDocument(markdown: "This document can be searched."))
        var opened = false
        var closed = false
        var focusedHost = false
        reader.onFindPresentationChange = { visible in
            if visible {
                opened = true
            } else if opened {
                if hostClaimsFocus { focusedHost = field.becomeFirstResponder() }
                closed = true
            }
        }
        try #require(reader.presentFind())
        try #require(await eventually { opened && reader.isFindPresented })
        reader.dismissFind()
        try #require(await eventually { closed && !reader.isFindPresented })
        if hostClaimsFocus {
            try #require(focusedHost)
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(field.isFirstResponder)
        } else {
            let scroll = try #require(reader.subviews.compactMap { $0 as? UIScrollView }.first)
            #expect(await eventually { scroll.isFirstResponder })
        }
    }

    @Test(arguments: [false, true]) func replacementPositionRequiresSharedURL(sharedURL: Bool) async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        host.view.addSubview(reader)
        let url = sharedURL ? URL(fileURLWithPath: "/tmp/reader-test.md") : nil
        let body = (0..<45).map { "Paragraph \($0) in the replacement fixture." }.joined(separator: "\n\n")
        let first = "# Start\n\n\(body)\n\n# End\n\n\(body)"
        var heading: String?
        reader.onPositionChange = { _, id in heading = id }
        reader.setDocument(MarkdownDocument(markdown: first), url: url)
        try #require(await eventually { heading == "start" })
        reader.scroll(toAnchorID: "end", animated: false)
        try #require(await eventually { heading == "end" })

        heading = nil
        reader.setDocument(MarkdownDocument(markdown: first + "\n\nA new last paragraph."), url: url)
        try #require(await eventually { heading != nil })
        #expect(heading == (sharedURL ? "end" : "start"))
    }

    @Test func swiftUIReplacementAppliesNewDocumentAnchor() async throws {
        let tail = (0..<35).map { "Paragraph \($0) after the heading." }.joined(separator: "\n\n")
        let replacement = MarkdownDocument(markdown: "# Replacement\n\n\(tail)\n\n# Restored\n\n\(tail)")
        let layout = RenderedDocument(replacement, width: 320, style: .init())
        let anchor = try #require(layout.readingAnchor(forAnchor: "restored"))

        let model = RestorationModel()
        let host = UIHostingController(rootView: RestorationHost(model: model))
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        try #require(await eventually { model.heading == "original" })

        model.anchor = anchor
        model.document = replacement
        try #require(await eventually { model.heading != "original" })
        #expect(model.heading == "restored")
    }

    @Test func navigationWaitsForAReattachedReader() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        host.view.addSubview(reader)
        let body = (0..<20).map { "Paragraph \($0) in the navigation fixture." }.joined(separator: "\n\n")
        var heading: String?
        reader.onPositionChange = { _, id in heading = id }
        reader.setDocument(MarkdownDocument(markdown: "# Start\n\n\(body)\n\n# Destination\n\n\(body)"))
        try #require(await eventually { heading == "start" })

        let scroll = try #require(reader.subviews.compactMap { $0 as? UIScrollView }.first)
        reader.removeFromSuperview()
        let detachedOffset = scroll.contentOffset
        reader.scroll(toAnchorID: "destination", animated: false)
        #expect(scroll.contentOffset == detachedOffset)

        host.view.addSubview(reader)
        try #require(await eventually { heading == "destination" })
    }

    @Test func topSourceLineKeepsANavigatedLineUntilTheReaderMoves() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        host.view.addSubview(reader)
        let count = 60
        reader.setDocument(
            MarkdownDocument(markdown: (0..<count).map { "Paragraph \($0)." }.joined(separator: "\n\n")))
        try #require(await eventually { reader.topSourceLine == 1 })

        // The last paragraph can't reach the top of the viewport.
        let last = count * 2 - 1
        reader.scroll(toSourceLine: last, animated: false)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(reader.topSourceLine == last)

        reader.removeFromSuperview()
        host.view.addSubview(reader)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(reader.topSourceLine == last)

        let scroll = try #require(reader.subviews.compactMap { $0 as? UIScrollView }.first)
        scroll.contentOffset.y -= 200
        #expect(try #require(reader.topSourceLine) < last)
    }

    private final class RestorationModel: ObservableObject {
        @Published var document = MarkdownDocument(markdown: "# Original\n\nThe first in-memory document.")
        var anchor: ReadingAnchor?
        var heading: String?
    }

    private struct RestorationHost: View {
        @ObservedObject var model: RestorationModel

        var body: some View {
            MarkdownReader(document: model.document, initialAnchor: model.anchor)
                .onMarkdownPositionChange { _, heading in model.heading = heading }
        }
    }

    @Test func teardownDeliversQueuedPositionAfterReleasingCoordinator() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        host.view.addSubview(reader)
        let tail = String(repeating: "\n\nA paragraph after the final heading.", count: 40)
        let document = MarkdownDocument(markdown: "# Start\n\nFirst section.\n\n# Destination" + tail)
        let layout = RenderedDocument(document, width: 320, style: .init())
        let destination = try #require(layout.readingAnchor(forAnchor: "destination"))
        var headings: [String] = []
        var coordinator: ReaderBridgeCoordinator? = ReaderBridgeCoordinator()
        coordinator?.configure(
            MarkdownReader(document: document).onMarkdownPositionChange { _, id in
                if let id { headings.append(id) }
            },
            view: reader)
        reader.setDocument(document)
        try #require(await eventually { headings.last == "start" })
        headings.removeAll()

        reader.scroll(to: destination, animated: false)
        coordinator?.finish(reader)
        coordinator = nil
        reader.removeFromSuperview()

        #expect(headings.isEmpty)
        try #require(await eventually { !headings.isEmpty })
        #expect(headings == ["destination"])
    }

    @Test(arguments: [false, true]) func swiftUIFactoryUpdatesInstalledAction(keyed: Bool) async throws {
        let model = FactoryModel()
        let host = UIHostingController(rootView: FactoryHost(model: model, keyed: keyed))
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        try #require(await eventually { control(in: host.view) != nil })
        let initial = try #require(control(in: host.view))

        model.mode = .second
        try #require(await eventually { control(in: host.view) !== initial })
        let updated = try #require(control(in: host.view))
        updated.sendActions(for: .primaryActionTriggered)
        #expect(model.invoked == .second)

        model.mode = .hidden
        #expect(await eventually { control(in: host.view) == nil })
    }

    @Test func responsiveRemoteStartsWhileTheFirstProviderIsSuspended() async throws {
        let provider = ImageGate()
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer {
            window.isHidden = true
            provider.release()
        }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        reader.setRemoteImages(MarkdownRemoteImages { url in await provider.resolve(url) })
        host.view.addSubview(reader)
        reader.setDocument(MarkdownDocument(markdown: """
            <img src="https://example.invalid/slow" alt="Slow" width="40" height="40">

            <img src="https://example.invalid/fast" alt="Fast" width="40" height="40">
            """))
        try #require(await eventually { provider.slow != nil })
        #expect(await eventually { provider.requestedFast })
    }

    @Test func sameFileEditsReuseRemoteImageCache() async throws {
        let host = UIViewController()
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let reader = MarkdownReaderView(frame: host.view.bounds)
        host.view.addSubview(reader)
        let scroll = try #require(reader.subviews.compactMap { $0 as? UIScrollView }.first)
        try await checkSameFileRemoteImageCache(reader) { scroll.contentSize.height }
    }

    @MainActor private final class ImageGate {
        var slow: CheckedContinuation<Void, Never>?
        var requestedFast = false

        func resolve(_ url: URL) async -> MarkdownImageResource? {
            if url.lastPathComponent == "slow" {
                await withCheckedContinuation { slow = $0 }
            } else if url.lastPathComponent == "fast" {
                requestedFast = true
            }
            return nil
        }

        func release() { slow?.resume(); slow = nil }
    }

    private func makeWindow(hosting host: UIViewController) -> UIWindow {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 460)
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map {
            UIWindow(windowScene: $0)
        } ?? UIWindow(frame: frame)
        window.frame = frame
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        return window
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func control(in view: UIView) -> UIControl? {
        if view.accessibilityIdentifier == "test-reader-control" { return view as? UIControl }
        for child in view.subviews {
            if let result = control(in: child) { return result }
        }
        return nil
    }

    @MainActor private final class FactoryModel: ObservableObject {
        enum Mode: Hashable { case first, second, hidden }
        let document = MarkdownDocument(markdown: "```swift\nlet sample = 42\n```")
        @Published var mode = Mode.first
        var invoked: Mode?
    }

    private struct FactoryHost: View {
        @ObservedObject var model: FactoryModel
        let keyed: Bool

        var body: some View {
            let mode = model.mode
            MarkdownReader(document: model.document)
                .markdownCodeBlockControl(id: keyed ? AnyHashable(mode) : nil) { block in
                    guard mode != .hidden else { return nil }
                    let button = UIButton(frame: block.frame)
                    button.accessibilityIdentifier = "test-reader-control"
                    button.addAction(UIAction { _ in model.invoked = mode }, for: .primaryActionTriggered)
                    return button
                }
        }
    }
}
#endif
