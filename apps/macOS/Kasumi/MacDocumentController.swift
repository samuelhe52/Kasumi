import AppKit

final class MacDocumentController: NSDocumentController {
    private final class OpenRequest {
        weak var source: NSWindow?

        init(source: NSWindow?) { self.source = source }
    }

    private var requests: [URL: [OpenRequest]] = [:]

    override var hasEditedDocuments: Bool {
        documents.contains(where: \.isDocumentEdited) || super.hasEditedDocuments
    }

    override func openDocument(
        withContentsOf url: URL, display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void
    ) {
        // AppKit otherwise tries to open a symlink as a distinct document type.
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        super.openDocument(withContentsOf: resolvedURL, display: displayDocument) { document, wasOpen, error in
            // Window restoration reopens documents another way, so it adds no history.
            if displayDocument, let document, !document.isDraft, let url = document.fileURL {
                MacHistory.shared.opened(url)
            }
            completionHandler(document, wasOpen, error)
        }
    }

    @objc func newSeparateWindow(_ sender: Any?) {
        createDocument(placement: .separate)
    }

    /// Handles New Tab when no document window is in the responder chain.
    @objc func newWindowForTab(_ sender: Any?) {
        createDocument(placement: .separate)
    }

    func newDocument(inTabOf window: NSWindow) {
        createDocument(placement: .tab(window))
    }

    private func createDocument(placement: MacDocumentWindowController.Placement) {
        do {
            guard let document = try openUntitledDocumentAndDisplay(false) as? MacDocument else { return }
            document.opensInSourceMode = true
            document.makeWindowControllers()
            for case let controller as MacDocumentWindowController in document.windowControllers {
                controller.placement = placement
            }
            document.showWindows()
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func pasteAsNewDocument(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        do {
            guard let document = try openUntitledDocumentAndDisplay(false) as? MacDocument else { return }
            document.setInitialText(text)
            document.updateChangeCount(.changeDone)
            document.makeWindowControllers()
            document.showWindows()
        } catch {
            NSApp.presentError(error)
        }
    }

    func open(_ url: URL, from source: NSWindow?, fragment: String?) {
        let key = url.standardizedFileURL.resolvingSymlinksInPath()
        let request = OpenRequest(source: source)
        requests[key, default: []].append(request)
        openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
            if let self {
                requests[key]?.removeAll { $0 === request }
                if requests[key]?.isEmpty == true { requests.removeValue(forKey: key) }
            }
            if let error {
                NSApp.presentError(error)
            } else if let fragment {
                (document as? MacDocument)?.session?.follow(fragment: fragment)
            }
        }
    }

    // MARK: - History

    func openHistory(_ url: URL, from source: NSWindow?) {
        if let found = MacHistory.shared.locate(url) {
            open(found, from: source, fragment: nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” can’t be found."
        alert.informativeText = "It may have been deleted, or its disk may not be connected."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Remove from History")
        if alert.runModal() == .alertSecondButtonReturn { MacHistory.shared.removeFile(url) }
    }

    @objc func openHistoryItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openHistory(url, from: NSApp.keyWindow)
    }

    @objc func reopenLastClosed(_ sender: Any?) {
        guard let url = MacHistory.shared.takeLastClosed() else { return }
        openHistory(url, from: NSApp.keyWindow)
    }

    @objc func clearHistory(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Clear all history?"
        alert.informativeText = "This also clears Open Recent. The files stay on your Mac."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        MacHistory.shared.clear()
        clearRecentDocuments(sender)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(openHistoryItem(_:)): true
        case #selector(reopenLastClosed(_:)): MacHistory.shared.canReopen
        case #selector(clearHistory(_:)): !MacHistory.shared.record.isEmpty || !recentDocumentURLs.isEmpty
        default: super.validateUserInterfaceItem(item)
        }
    }

    func destination(for window: NSWindow, url: URL?) -> NSWindow? {
        if let key = url?.standardizedFileURL.resolvingSymlinksInPath(),
            let source = requests[key]?.first?.source,
            source !== window, source.windowController?.document is MacDocument, !source.isMiniaturized
        {
            // The source may now be a background tab. Its selected sibling
            // represents the same group and tells us whether it is still shown.
            let selected = source.tabGroup?.selectedWindow ?? source
            if selected.isVisible && !selected.isMiniaturized { return selected }
        }

        let candidates = NSApp.orderedWindows.filter {
            $0 !== window && $0.isVisible && !$0.isMiniaturized
                && ($0.windowController?.document as? MacDocument)?.isInViewingMode == false
        }
        return candidates.first(where: \.isOnActiveSpace) ?? candidates.first
    }
}
