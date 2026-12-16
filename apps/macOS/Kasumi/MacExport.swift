import AppKit
@_spi(KasumiApp) import KasumiMarkdown
import Observation
import PDFKit
import SwiftUI

extension MacReaderSession {
    var canExport: Bool {
        document.previewIsCurrent && !outputInProgress && source.pendingText == nil
    }

    func showExport() {
        guard canExport, document.snapshot != nil, let window, window.attachedSheet == nil else { return }
        outputInProgress = true
        MacExportJob(session: self).present(for: window)
    }
}

@MainActor @Observable
final class MacExportJob: NSObject, @MainActor PDFViewDelegate {
    let session: MacReaderSession
    private(set) var preview: MacExportPreview?
    private(set) var previewError: String?
    private(set) var printing = false
    @ObservationIgnored private var generation: Task<ExportContent, Error>?
    @ObservationIgnored private var generationID = UUID()

    init(session: MacReaderSession) { self.session = session }

    func request(for configuration: MacExportConfiguration) -> MacExportRequest? {
        guard session.document.previewIsCurrent, session.source.pendingText == nil,
            let snapshot = session.document.snapshot
        else { return nil }
        return MacExportRequest(
            revision: snapshot.revision, title: session.document.title,
            style: configuration.resolvedStyle(session.style), configuration: configuration)
    }

    func refresh(_ request: MacExportRequest?) async {
        guard !closed, !Task.isCancelled else { return }
        let id = UUID()
        generationID = id
        generation?.cancel()
        previewError = nil
        error = nil
        guard let request, preview?.request != request else { return }
        do {
            try await Task.sleep(for: .milliseconds(240))
            _ = await generation?.result
            try Task.checkCancellation()
            guard !closed, id == generationID, self.request(for: request.configuration) == request,
                let document = session.document.snapshot?.parsed
            else { return }
            let task = Task.detached(priority: .userInitiated) { try await request.render(document) }
            generation = task
            let content = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !closed, id == generationID, !Task.isCancelled else { return }
            preview = try MacExportPreview(request: request, content: content)
            generation = nil
        } catch {
            guard !closed, id == generationID, !Task.isCancelled else { return }
            generation = nil
            previewError = error.localizedDescription
        }
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        session.openLink(url)
    }

    func printPreview(_ preview: MacExportPreview) {
        guard !busy, !closed, let sheet, let pdf = preview.pdf,
            request(for: preview.request.configuration) == preview.request
        else { return }
        do {
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.paperSize = preview.request.configuration.paper.size
            let operation = try MacReaderSession.printOperation(pdf, title: preview.request.title, info: info)
            printing = true
            operation.runModal(
                for: sheet, delegate: self, didRun: #selector(printEnded(_:success:context:)), contextInfo: nil)
        } catch { self.error = error.localizedDescription }
    }

    @objc private func printEnded(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        printing = false
    }

    private(set) var choosingDestination = false
    private(set) var rendering = false
    var busy: Bool { choosingDestination || rendering || printing }
    private(set) var cancelling = false
    private(set) var progress: DocumentExportProgress?
    private(set) var error: String?

    @ObservationIgnored private weak var sheet: NSWindow?
    @ObservationIgnored private var panel: NSSavePanel?
    @ObservationIgnored private var worker: Task<Void, Error>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var dismissAfterDestination = false

    func present(for window: NSWindow) {
        let view = MacExportSheet(job: self)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.minSize]
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled, .resizable]
        let screen = window.screen?.visibleFrame.size ?? CGSize(width: 1200, height: 900)
        sheet.setContentSize(CGSize(width: min(1000, screen.width - 80), height: min(720, screen.height - 120)))
        sheet.title = "Export"
        self.sheet = sheet
        NotificationCenter.default.addObserver(
            self, selector: #selector(parentWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        window.beginSheet(sheet) { _ in self.sheetDidEnd() }
    }

    func chooseDestination(_ preview: MacExportPreview, onSuccess: @escaping () -> Void) {
        let options = preview.request.configuration
        guard !busy, !closed, let sheet else { return }
        choosingDestination = true
        let panel = NSSavePanel()
        panel.allowedContentTypes = [options.format.contentType]
        panel.nameFieldStringValue = options.format.filename(for: preview.request.title)
        panel.canCreateDirectories = true
        self.panel = panel
        panel.beginSheetModal(for: sheet) { [weak self] response in
            guard let self, !self.closed else { return }
            let url = self.panel?.url
            self.panel = nil
            self.choosingDestination = false
            if self.dismissAfterDestination {
                self.dismiss()
            } else if response == .OK, let url {
                self.start(preview, to: url, onSuccess: onSuccess)
            }
        }
    }

    private func start(_ preview: MacExportPreview, to url: URL, onSuccess: @escaping () -> Void) {
        let options = preview.request.configuration
        progress = nil
        guard request(for: options) == preview.request, let document = session.document.snapshot?.parsed else {
            error = String(localized: "The document changed before export began. Try again once it has updated.")
            return
        }
        rendering = true
        error = nil
        let style = preview.request.style
        let content = preview.content
        let (updates, continuation) = AsyncStream<DocumentExportProgress>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let worker = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            try Task.checkCancellation()
            switch content {
            case .pdf(let data):
                try DocumentExport.writePDF(data, to: url) { continuation.yield($0) }
            case .image:
                // A save panel may outlive the remote image cache entries used for preview.
                await DocumentExport.preloadImages(document)
                try Task.checkCancellation()
                try DocumentExport.writeImage(
                    document, style: style, width: options.width, options: options.imageOptions, to: url
                ) {
                    continuation.yield($0)
                }
            }
        }
        self.worker = worker
        Task {
            for await update in updates where !closed && !cancelling { progress = update }
            let result = await worker.result
            self.worker = nil
            cancelling = false
            rendering = false
            if closed {
                releaseOutput()
            } else {
                switch result {
                case .success:
                    onSuccess()
                    dismiss()
                case .failure(let failure):
                    if !worker.isCancelled, !(failure is CancellationError) { error = failure.localizedDescription }
                }
            }
        }
    }

    func cancelOrDismiss() {
        if let worker {
            cancelling = true
            worker.cancel()
        } else if !busy {
            dismiss()
        }
    }

    @objc private func parentWillClose(_ notification: Notification) { dismiss() }

    private func dismiss() {
        guard !closed else { return }
        if let panel {
            // End the host sheet only after the attached save panel has ended.
            guard !dismissAfterDestination else { return }
            dismissAfterDestination = true
            panel.cancel(nil)
            return
        }
        let sheet = self.sheet
        sheetDidEnd()
        if let sheet { sheet.sheetParent?.endSheet(sheet) }
    }

    private func sheetDidEnd() {
        guard !closed else { return }
        closed = true
        generation?.cancel()
        NotificationCenter.default.removeObserver(self)
        panel?.cancel(nil)
        panel = nil
        // The document stays locked until the detached worker has stopped.
        if let worker { worker.cancel() } else { releaseOutput() }
    }

    private func releaseOutput() {
        let pending = generation
        Task {
            _ = await pending?.result
            session.outputInProgress = false
        }
    }
}
