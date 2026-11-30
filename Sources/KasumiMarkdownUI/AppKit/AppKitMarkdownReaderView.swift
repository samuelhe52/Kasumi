#if os(macOS)
import AppKit
import KasumiMarkdown
import os

/// A read-only Markdown viewport backed by immutable, progressively refined layouts.
@MainActor public final class MarkdownReaderView: NSView, NSUserInterfaceValidations {
    /// Changing the style lays the document out again.
    public var style = RenderStyle() {
        didSet { if style != oldValue { invalidateLayout() } }
    }
    /// The scroller class for the reader and its horizontally scrolling tables.
    /// Defaults to AppKit's standard scroller. AppKit determines overlay support for custom classes.
    public var scrollerClass: NSScroller.Type = NSScroller.self {
        didSet { if scrollerClass != oldValue { replaceScrollers() } }
    }
    /// Pauses background work and closes Find while false. The scroll position is kept.
    public var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                requestLayout()
                resumePendingFind()
            } else {
                closeFindBar()
                canvas.endDrag()
                cancelWork()
                find.finder.cancelFindIndicator()
            }
        }
    }
    /// Reports the reading anchor and the outline ID of the current section, or nil before the first heading.
    public var onPositionChange: ((ReadingAnchor, String?) -> Void)?
    /// Receives every link that doesn't point into the current document.
    public var onOpenLink: ((URL) -> Void)?
    public var onFindPresentationChange: ((Bool) -> Void)?
    public var onFindResultChange: ((FindResult) -> Void)?

    private let scrollView = ReaderVerticalScrollView()
    let canvas = ReaderCanvas()
    let find = ReaderNativeFind()
    private var document: MarkdownDocument?
    private var documentURL: URL?
    private var installedDocument: UUID?
    private var generation = UUID()
    private var installedGeneration: UUID?
    private var session: DocumentReflowSession?
    private var state = ReaderReflowState()
    private var anchor = ReaderReflowAnchorState()
    private var pendingReveal: Reveal?
    private var layoutTask: Task<Void, Never>?
    private var layoutJob: ReaderLayoutJob?
    private var layoutCost = Duration.zero
    /// The height changed since the anchor last placed the viewport.
    private var needsReanchor = false
    private var warmup: Task<Void, Never>?
    private var warmupID = UUID()
    private var adjusting = false
    private var previousViewport = CGRect.zero
    private var installedHeight: CGFloat = 0
    private var sectionPositions: [(y: CGFloat, id: String)] = []
    private var outline: [OutlineItem] = []
    /// What was navigated to stays current until the viewport moves, even if it
    /// could not reach the top of the viewport.
    private var navigated: (section: String?, line: Int?, target: RevealTarget)?
    private var navigationID = 0
    private var animatingScroll = false
    private var navigating = false
    private var lastPosition: (ReadingAnchor, String?)?
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    /// Matching the window spares a color conversion each time the bitmap is drawn.
    private var paintColorSpace: CGColorSpace {
        window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }
    private var sessionScale: CGFloat = 0
    private var configuration: MarkdownRemoteImages?
    private var resourceRevision = 0
    private var imageResources = ReaderImageResources(nil)
    private let images = ReaderViewportImages()
    private var tableViews: [Int: ReaderTableScrollView] = [:]
    private(set) var tableOffsets: [Int: CGFloat] = [:]
    private(set) var rendered: RenderedDocument?
    private var customFind = ProgrammaticFind()
    private var highlightIndex: ReaderHighlightIndex?

    private let signposter = OSSignposter(subsystem: "com.samuelhe.Kasumi.MarkdownReader", category: "Reflow")
    private var installations = 0
    private var layoutMilliseconds: Double?
    private var warmupMilliseconds: Double?
    package var readerPreparesForScrolling = true {
        didSet {
            if readerPreparesForScrolling { scheduleWarmup() } else { cancelWarmup() }
        }
    }
    /// How long a resize may hold the main thread so text reflows with its container.
    var resizeLayoutBudget: Duration = .milliseconds(10)
    package var onReaderLayout: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        canvas.owner = self
        find.owner = self
        scrollView.owner = self
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = canvas
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        NotificationCenter.default.addObserver(
            self, selector: #selector(userWillScroll), name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView)
        addSubview(scrollView)
        find.finder.client = find
        find.finder.findBarContainer = find
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("Use init(frame:) instead") }

    deinit {
        layoutTask?.cancel()
        warmup?.cancel()
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) { canvas.copy(sender) }
    public override func selectAll(_ sender: Any?) { canvas.selectAll(sender) }
    public override func performTextFinderAction(_ sender: Any?) { canvas.performTextFinderAction(sender) }
    public override func centerSelectionInVisibleArea(_ sender: Any?) {
        if let range = find.selection ?? canvas.selection { reveal(.centerSelection(range), animated: false) }
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        canvas.validateUserInterfaceItem(item)
    }

    public override func layout() {
        super.layout()
        viewportChanged()
        layoutWithinResizeBudget()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            closeFindBar()
            canvas.endDrag()
            cancelWork()
        } else {
            if sessionScale != scale { invalidateLayout() }
            requestLayout()
            resumePendingFind()
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if sessionScale != scale { invalidateLayout() }
    }

    /// Preserves position on same-file replacement unless an explicit anchor is supplied.
    public func setDocument(_ document: MarkdownDocument, url: URL? = nil, restoring anchor: ReadingAnchor? = nil) {
        let sameDocument = document.readerIdentity == self.document?.readerIdentity
        if sameDocument, documentURL == url {
            if let anchor { scroll(to: anchor, animated: false) }
            return
        }
        let sameFile = url != nil && documentURL == url
        let restored = anchor ?? (
            sameDocument || sameFile ? rendered?.readingAnchor(atY: viewport.minY) ?? self.anchor.value : nil
        )
        documentURL = url
        cancelWork()
        session = nil
        adjusting = true
        find.noteStringWillChange()
        self.document = document
        outline = document.outline
        if !sameFile { imageResources = ReaderImageResources(configuration) }
        installedDocument = nil
        installedGeneration = nil
        rendered = nil
        sectionPositions = []
        navigated = nil
        lastPosition = nil
        installations = 0
        layoutMilliseconds = nil
        anchorStateReset(restoring: restored)
        canvas.replaceDocument()
        customFind.clear()
        highlightIndex = nil
        tableOffsets.removeAll()
        removeTableViews()
        updateCanvasFrame(size: .zero)
        scrollDirectly(top: 0)
        adjusting = false
        restartSession()
        onFindResultChange?(customFind.result)
    }

    /// Invalidate geometry after resources such as system fonts become available.
    public func invalidateLayout() { restartSession() }

    public func setRemoteImages(_ configuration: MarkdownRemoteImages?, revision: Int = 0) {
        guard self.configuration?.id != configuration?.id || resourceRevision != revision else { return }
        self.configuration = configuration
        resourceRevision = revision
        imageResources = ReaderImageResources(configuration)
        // Do not leave pixels from a revoked provider visible during replacement.
        if self.rendered?.hasReaderImages == true {
            rendered = nil
            canvas.preview = nil
            canvas.endDrag()
            canvas.invalidateLinkCursors()
            canvas.needsDisplay = true
            removeTableViews()
        }
        restartSession()
    }

    public func scroll(to anchor: ReadingAnchor, animated: Bool = true) {
        reveal(.anchor(anchor), animated: animated)
    }

    public func scroll(toAnchorID id: String, animated: Bool = true) {
        reveal(.heading(id), animated: animated)
    }

    package var topSourceLine: Int? {
        guard installedDocument == document?.readerIdentity else { return nil }
        if case .sourceLine(let line)? = pendingReveal?.target { return line }
        return navigated?.line ?? rendered?.readerSourceLine(atY: viewport.minY)
    }

    package func scroll(toSourceLine line: Int, animated: Bool) {
        reveal(.sourceLine(line), animated: animated)
    }

    private func anchorStateReset(restoring restored: ReadingAnchor?) {
        anchor = ReaderReflowAnchorState()
        if let restored { anchor.navigate(to: restored) }
        pendingReveal = restored.map { Reveal(target: .anchor($0)) }
    }

    private func restartSession() {
        guard let document else { return }
        anchor.captureIfNeeded(in: rendered, atY: viewport.minY, restoring: nil)
        cancelWork()
        generation = UUID()
        sessionScale = scale
        session = DocumentReflowSession(
            document, style: style, scrollableTables: true, readerDisplayScale: sessionScale,
            readerResources: imageResources, preparesLocalImageLayout: true)
        requestLayout()
    }

    private func cancelWork() {
        state.stop()
        cancelWarmup()
        warmupMilliseconds = nil
        images.stop()
        // Do not cancel the single publisher. Let its active render drain;
        // the stopped state and generation reject any stale completion.
    }

    /// What a toolbar or title bar covers while the document continues beneath it.
    private var topInset: CGFloat { scrollView.contentView.contentInsets.top }
    /// The part of the document that no toolbar covers.
    var viewport: CGRect {
        var bounds = scrollView.contentView.bounds
        bounds.origin.y += topInset
        bounds.size.height = max(0, bounds.height - topInset)
        return bounds
    }
    var nativeFindBarContainer: any NSTextFinderBarContainer { scrollView }
    private var canLayout: Bool { isActive && window != nil }

    @objc private func boundsChanged() { viewportChanged() }

    private func replaceScrollers() {
        let origin = scrollView.contentView.bounds.origin
        let wasAdjusting = adjusting
        adjusting = true
        scrollView.verticalScroller = scrollerClass.init(frame: scrollView.verticalScroller?.frame ?? .zero)
        scrollView.tile()
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        for tableView in tableViews.values {
            tableView.replaceHorizontalScroller(with: scrollerClass)
        }
        adjusting = wasAdjusting
        viewportChanged()
    }

    private func viewportChanged() {
        guard !adjusting else { return }
        var now = viewport
        guard now != previousViewport else { return }
        if now.size != previousViewport.size {
            adjusting = true
            updateCanvasFrame(size: rendered?.size ?? .zero)
            adjusting = false
            now = viewport
        }
        let sizeChanged = now.size != previousViewport.size
        // The reflow belongs in this view's layout pass, before the new width displays.
        if now.width != previousViewport.width { needsLayout = true }
        if now.height != previousViewport.height { needsReanchor = true }
        previousViewport = now
        cancelWarmup()
        if !sizeChanged, !navigating { navigated = nil }
        if !sizeChanged, rendered != nil, pendingReveal == nil {
            anchor.moved(in: rendered, atY: max(0, now.minY))
            needsReanchor = false
        }
        updateTables()
        canvas.invalidateLinkCursors()
        requestLayout()
        findBarVisibilityChanged()
        publishPosition()
    }

    private func requestLayout() {
        guard canLayout, session != nil else { return }
        let viewport = viewport
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return }
        updateImages()
        if rendered?.size.width != viewport.width {
            cancelWarmup()
            warmupMilliseconds = nil
        }
        if installedGeneration == generation, let rendered, rendered.size.width == viewport.width, pendingReveal == nil,
            let installed = state.installed, placeViewportIfCovered(by: rendered)
        {
            state.request(width: installed.width, generation: generation, anchor: installed.anchor, height: installed.height)
        } else {
            anchor.captureIfNeeded(in: rendered, atY: max(0, viewport.minY), restoring: nil)
            state.request(width: viewport.width, generation: generation, anchor: anchor.value, height: viewport.height)
        }
        guard layoutTask == nil, state.needsLayout else {
            scheduleWarmup()
            return
        }
        cancelWarmup()
        layoutTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.canLayout, let job = self.nextLayoutJob() {
                let request = job.request
                let output = await job.task.value
                // A resize took over while this task was suspended.
                guard self.layoutJob === job else { continue }
                self.layoutCost = output.cost
                let next = output.document
                let rect = self.paintRect(next, width: request.width, height: request.height)
                guard self.state.accepts(request, coversDesiredViewport: !next.needsLayout(in: rect)) else {
                    self.layoutJob = nil
                    _ = self.state.complete(request)
                    continue
                }
                var preview = output.preview
                if preview?.rect != rect {
                    // The target moved after the job captured its anchor.
                    preview = await job.paint(next, rect: rect)
                    guard self.layoutJob === job else { continue }
                }
                self.finish(job, with: next, preview: preview)
            }
            self?.layoutTask = nil
            if self?.state.needsLayout == true { self?.requestLayout() } else { self?.scheduleWarmup() }
        }
    }

    private func nextLayoutJob() -> ReaderLayoutJob? {
        if let layoutJob { return layoutJob }
        guard let session, let request = state.begin() else { return nil }
        let job = ReaderLayoutJob(
            request, session: session, scale: scale, colorSpace: paintColorSpace, signposter: signposter)
        layoutJob = job
        return job
    }

    private func finish(_ job: ReaderLayoutJob, with next: RenderedDocument, preview: ReaderViewportBitmap?) {
        let request = job.request
        layoutJob = nil
        let rect = paintRect(next, width: request.width, height: request.height)
        guard state.complete(request, coversDesiredViewport: !next.needsLayout(in: rect)), canLayout else { return }
        let interval = signposter.beginInterval("Install", id: signposter.makeSignpostID())
        let previousFind = install(next, preview: preview, top: rect.isNull ? 0 : rect.minY, height: request.height)
        signposter.endInterval("Install", interval)
        layoutMilliseconds = Self.milliseconds(since: job.start)
        didInstall(previousFind: previousFind)
    }

    /// Waits briefly for a width change to reflow, so text and container change
    /// together. A slower layout keeps the resize responsive and installs later.
    private func layoutWithinResizeBudget() {
        guard canLayout, installedGeneration == generation, rendered != nil, pendingReveal == nil,
            rendered?.size.width != viewport.width, layoutCost < resizeLayoutBudget
        else { return }
        if let layoutJob {
            guard layoutJob.result != nil else { return }
            // Its layout is done but superseded before it could be shown.
            state.discard(layoutJob.request)
            self.layoutJob = nil
        }
        guard let job = nextLayoutJob(), let output = job.wait(for: resizeLayoutBudget) else { return }
        layoutCost = output.cost
        finish(job, with: output.document, preview: output.preview)
    }

    /// Whether the layout covers the viewport and its scroll buffer. A new height
    /// may have displaced the viewport, so this returns it to the anchored place.
    private func placeViewportIfCovered(by rendered: RenderedDocument) -> Bool {
        let viewport = viewport
        // The anchor names a line, so don't snap a viewport that is still on it.
        let displaced = needsReanchor && rendered.readingAnchor(atY: max(0, viewport.minY)) != anchor.value
        let target = displaced ? paintRect(rendered, width: viewport.width, height: viewport.height) : viewport
        guard !rendered.needsLayout(in: target.insetBy(dx: 0, dy: -viewport.height * 0.75)) else { return false }
        guard needsReanchor else { return true }
        needsReanchor = false
        installedHeight = viewport.height
        adjusting = true
        if displaced { scrollDirectly(top: target.isNull ? 0 : target.minY) }
        retainVisibleDestination(in: rendered)
        previousViewport = self.viewport
        updateTables()
        adjusting = false
        return true
    }

    private func paintRect(_ next: RenderedDocument, width: CGFloat, height: CGFloat) -> CGRect {
        let semanticTop = anchor.value.flatMap { next.y(for: $0) } ?? 0
        let top = pendingReveal.flatMap { revealGeometry($0.target, in: next)?.top } ?? semanticTop
        return ReaderLayoutJob.visibleRect(of: next, top: top, width: width, height: height)
    }

    private func install(
        _ next: RenderedDocument, preview: ReaderViewportBitmap?, top: CGFloat, height: CGFloat
    ) -> FindResult {
        adjusting = true
        // A Find reveal can refine the viewport asynchronously. Keep AppKit's
        // pending indicator alive until the same layout's match is on screen.
        let refinesViewport = installedGeneration == generation && rendered?.size.width == next.size.width
        if !refinesViewport { find.finder.cancelFindIndicator() }
        rendered = next
        // A legacy scroller's gutter is outside the canvas.
        let paper = NSColor(cgColor: next.backgroundColor) ?? .textBackgroundColor
        if scrollView.backgroundColor != paper { scrollView.backgroundColor = paper }
        if !scrollView.drawsBackground { scrollView.drawsBackground = true }
        installedGeneration = generation
        installedHeight = height
        needsReanchor = height != viewport.height
        sectionPositions = outline.compactMap { item in next.readerAnchorY(for: item.id).map { (y: $0, id: item.id) } }
            .sorted { $0.y < $1.y }
        canvas.preview = preview
        updateCanvasFrame(size: next.size)
        scrollDirectly(top: top)
        if installedDocument != document?.readerIdentity, let identity = document?.readerIdentity {
            anchor.didInstall(next, revision: identity, atY: viewport.minY)
            find.installString(next.readerSemanticText)
            installedDocument = identity
        }
        if let reveal = pendingReveal, let geometry = revealGeometry(reveal.target, in: next) {
            if let rect = geometry.horizontalTarget { revealHorizontally(rect) }
            let visible = viewport.intersection(CGRect(origin: .zero, size: next.size))
            if next.needsLayout(in: visible), anchor.value != geometry.anchor {
                anchor.navigate(to: geometry.anchor)
            } else {
                pendingReveal = nil
                navigated = destination(of: reveal.target, top: geometry.top)
                anchor.moved(in: next, atY: viewport.minY)
            }
        } else {
            retainVisibleDestination(in: next)
            pendingReveal = nil // A missing fragment is not a persistent scroll request.
        }
        previousViewport = viewport
        updateTables(refresh: true)
        let previousFind = customFind.result
        customFind.install(next)
        highlightIndex = ReaderHighlightIndex(customFind.ranges, in: next)
        if refinesViewport { find.finder.findIndicatorNeedsUpdate = true }
        canvas.needsDisplay = true
        installations += 1
        adjusting = false
        updateImages()
        return previousFind
    }

    private func didInstall(previousFind: FindResult) {
        if pendingReveal != nil || installedHeight != viewport.height || rendered?.size.width != viewport.width {
            requestLayout()
        }
        if previousFind != customFind.result { customFindDidChange(reveal: previousFind.currentIndex == nil) }
        if find.presentationPending, canPresentFind { _ = presentFind() }
        canvas.invalidateLinkCursors()
        NSAccessibility.post(element: canvas, notification: .layoutChanged)
        publishPosition()
        onReaderLayout?()
    }

    private func updateCanvasFrame(size: CGSize) {
        // Keep the paper backing in step with AppKit while the prior layout is still on screen.
        let bounds = viewport
        let frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, size.height))
        if canvas.frame != frame { canvas.frame = frame }
    }

    private func cancelWarmup() {
        warmupID = UUID()
        warmup?.cancel()
        warmup = nil
    }

    private func scheduleWarmup() {
        guard readerPreparesForScrolling, canLayout, warmup == nil, layoutTask == nil, !state.needsLayout,
            installedGeneration == generation, rendered?.hasEstimatedGeometry == true, let session
        else { return }
        let expected = generation
        let width = viewport.width
        let id = UUID()
        warmupID = id
        warmup = Task(priority: .utility) { [weak self] in
            defer { if self?.warmupID == id { self?.warmup = nil } }
            do {
                try await Task.sleep(for: .milliseconds(200))
                guard let self, self.canLayout, self.generation == expected, self.layoutTask == nil,
                    self.viewport.width == width
                else { return }
                let start = ContinuousClock.now
                guard let full = try await session.prepareForScrolling(width: width) else { return }
                try Task.checkCancellation()
                let height = self.viewport.height
                let rect = self.paintRect(full, width: width, height: height)
                let scale = self.scale
                let space = self.paintColorSpace
                let preview = await Task.detached(priority: .utility) {
                    ReaderViewportBitmap.paint(
                        full, rect: rect, scale: scale, colorSpace: space, excludingScrollableTables: true)
                }.value
                try Task.checkCancellation()
                guard self.canLayout, self.generation == expected, self.layoutTask == nil, !self.state.needsLayout,
                    self.viewport.size == CGSize(width: width, height: height)
                else { return }
                let previousFind = self.install(full, preview: preview, top: rect.isNull ? 0 : rect.minY, height: height)
                self.warmupMilliseconds = Self.milliseconds(since: start)
                self.didInstall(previousFind: previousFind)
            } catch is CancellationError {
                // Canceled idle work keeps whatever preparation it finished at this width.
            } catch {
                self?.signposter.emitEvent("IdlePreparationFailed")
            }
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    private func updateImages() {
        guard canLayout, installedGeneration == generation, let rendered else {
            images.stop()
            return
        }
        let viewport = self.viewport
        images.update(
            rendered, in: viewport, overscan: max(topInset, viewport.height * 0.25), tableOffsets: tableOffsets,
            invalidate: { [weak self] in self?.invalidateImage($0) },
            relayout: { [weak self] in self?.restartSession() })
    }

    private func invalidateImage(_ region: ReaderImageRegion) {
        if let id = region.tableID { tableViews[id]?.tableCanvas.setNeedsDisplay(region.rect.insetBy(dx: -1, dy: -1)) }
        else { canvas.invalidateImage(in: region.rect) }
    }

    /// Whether native Find may be requested. First presentation waits for layout.
    public var canPresentFind: Bool { isActive && document != nil }
    public var isFindPresented: Bool { find.isFindBarVisible }

    @discardableResult public func presentFind() -> Bool {
        guard canPresentFind else { return false }
        if isFindPresented { return true }
        guard canLayout, rendered != nil, installedGeneration == generation else {
            find.presentationPending = true
            return true
        }
        find.presentationPending = false
        let finder = find.finder
        guard finder.validateAction(.showFindInterface) else { return false }
        clearFind()
        window?.makeFirstResponder(canvas)
        finder.performAction(.showFindInterface)
        return isFindPresented
    }

    public func dismissFind() {
        find.presentationPending = false
        closeFindBar()
    }

    private func resumePendingFind() {
        if find.presentationPending, canPresentFind { presentFind() }
    }

    private func closeFindBar() {
        if isFindPresented { find.finder.performAction(.hideFindInterface) }
        if case .nativeFindMatch? = pendingReveal?.target { userWillScroll() }
        if isFindPresented { find.isFindBarVisible = false }
        find.clearSelection()
    }

    public func setFindQuery(_ query: String, options: SearchOptions = []) {
        dismissFind()
        if case .findMatch? = pendingReveal?.target { userWillScroll() }
        guard !query.isEmpty else { clearFind(); return }
        customFind.setQuery(query, options: options, in: installedGeneration == generation ? rendered : nil)
        customFindDidChange(reveal: true)
    }

    public func moveToFindMatch(_ direction: FindDirection) {
        guard !isFindPresented, !find.presentationPending else { return }
        customFind.move(direction)
        customFindDidChange(reveal: true)
    }

    public func clearFind() {
        let before = customFind.result
        customFind.clear()
        highlightIndex = nil
        if case .findMatch? = pendingReveal?.target { userWillScroll() }
        setHighlightsNeedDisplay()
        if before != customFind.result { onFindResultChange?(customFind.result) }
    }

    private func customFindDidChange(reveal: Bool) {
        highlightIndex = rendered.flatMap { ReaderHighlightIndex(customFind.ranges, in: $0) }
        if reveal, let rendered, let index = customFind.currentIndex,
            let range = rendered.readerSemanticRange(for: customFind.ranges[index])
        {
            self.reveal(.findMatch(range), animated: false)
        }
        setHighlightsNeedDisplay()
        onFindResultChange?(customFind.result)
    }

    func findBarVisibilityChanged() {
        guard isFindPresented != reportedFindVisibility else { return }
        reportedFindVisibility = isFindPresented
        if isFindPresented {
            clearFind()
        } else {
            if case .nativeFindMatch? = pendingReveal?.target { userWillScroll() }
            find.clearSelection()
        }
        onFindPresentationChange?(isFindPresented)
    }

    private var reportedFindVisibility = false

    func validateFindAction(_ action: NSTextFinder.Action) -> Bool {
        if action == .showFindInterface { return canPresentFind }
        return rendered != nil && isActive && find.finder.validateAction(action)
    }

    func performFindAction(_ action: NSTextFinder.Action) {
        if action == .showFindInterface {
            if isFindPresented {
                find.finder.performAction(action)
            } else {
                _ = presentFind()
            }
            return
        }
        if action == .hideFindInterface { dismissFind(); return }
        // A command from another pane commits its active Find field and makes
        // this reader the native Find client. This reader's own Find bar already
        // drives its client, so its field keeps focus, query and caret.
        let editsOwnFindBar = find.findBarView.map {
            (window?.firstResponder as? NSView)?.isDescendant(of: $0) == true
        } ?? false
        if !editsOwnFindBar { window?.makeFirstResponder(canvas) }
        guard validateFindAction(action) else { return }
        clearFind()
        find.finder.performAction(action)
    }

    package func finish() {
        publishPosition()
        isActive = false
    }

    private enum RevealTarget: Sendable {
        case anchor(ReadingAnchor)
        case heading(String)
        case sourceLine(Int)
        case range(NSRange)
        case centerSelection(NSRange)
        case findMatch(NSRange)
        case nativeFindMatch(NSRange)
    }

    private struct Reveal {
        let target: RevealTarget
    }

    func revealText(_ range: NSRange) { reveal(.range(range), animated: false) }
    func revealNativeFindMatch(_ range: NSRange) { reveal(.nativeFindMatch(range), animated: false) }

    private func reveal(_ target: RevealTarget, animated: Bool) {
        guard document != nil else { return }
        guard canLayout, installedGeneration == generation, let rendered,
            let geometry = revealGeometry(target, in: rendered)
        else {
            // A missing fragment leaves the current destination alone.
            if installedGeneration != generation || rendered == nil || !canLayout {
                stopScrollAnimation()
                navigationID += 1
                pendingReveal = Reveal(target: target)
                if case .anchor(let destination) = target { anchor.navigate(to: destination) }
                requestLayout()
            }
            return
        }
        stopScrollAnimation()
        navigated = nil
        navigationID += 1
        let top = max(0, min(max(0, rendered.size.height - viewport.height), geometry.top))
        let rect = CGRect(origin: CGPoint(x: 0, y: top), size: viewport.size)
            .intersection(CGRect(origin: .zero, size: rendered.size))
        if rendered.needsLayout(in: rect) {
            pendingReveal = Reveal(target: target)
            anchor.navigate(to: geometry.anchor)
            requestLayout()
            return
        }
        pendingReveal = nil
        if let horizontalTarget = geometry.horizontalTarget { revealHorizontally(horizontalTarget) }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, abs(top - viewport.minY) > 0.5 {
            animatingScroll = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.allowsImplicitAnimation = true
                scrollView.contentView.animator().setBoundsOrigin(CGPoint(x: 0, y: top - topInset))
            } completionHandler: { [weak self, generation, navigationID] in
                Task { @MainActor in
                    guard let self, self.navigationID == navigationID else { return }
                    self.animatingScroll = false
                    guard self.generation == generation,
                        abs(self.viewport.minY - top) < 0.5
                    else { return }
                    self.navigated = self.destination(of: target, top: geometry.top)
                    self.publishPosition()
                }
            }
        } else {
            navigating = true
            scrollDirectly(top: top)
            navigated = destination(of: target, top: geometry.top)
            viewportChanged()
            navigating = false
            publishPosition()
        }
    }

    /// A reflow can move a clamped destination out of the viewport.
    private func retainVisibleDestination(in rendered: RenderedDocument) {
        guard let target = navigated?.target else { return }
        guard let top = revealGeometry(target, in: rendered)?.top, top > viewport.minY - 13,
            top + 13 < viewport.maxY
        else {
            navigated = nil
            return
        }
        navigated = destination(of: target, top: top)
    }

    private func destination(
        of target: RevealTarget, top: CGFloat
    ) -> (section: String?, line: Int?, target: RevealTarget)? {
        switch target {
        case .heading(let fragment):
            let id = DocumentLink.anchorKey(fragment)
            return outline.first { $0.id == id }.map { ($0.id, $0.sourceLine, target) }
        case .sourceLine(let line):
            guard viewport.minY < top - 0.5 else { return (nil, line, target) }
            return (sectionPositions.last { $0.y <= top + 12.5 }?.id, line, target)
        default:
            return nil
        }
    }

    private func revealGeometry(
        _ target: RevealTarget, in rendered: RenderedDocument
    ) -> (anchor: ReadingAnchor, top: CGFloat, horizontalTarget: CGRect?)? {
        switch target {
        case .anchor(let anchor):
            return rendered.y(for: anchor).map { (anchor, $0, nil) }
        case .heading(let id):
            guard let anchor = rendered.readingAnchor(forAnchor: id), let y = rendered.y(for: anchor) else { return nil }
            return (anchor, y - 12, nil)
        case .sourceLine(let line):
            guard let top = rendered.readerSourceTop(for: line) else { return nil }
            let clamped = min(top, max(0, rendered.size.height - viewport.height))
            return (rendered.readingAnchor(atY: clamped), top, nil)
        case .range(let range), .centerSelection(let range), .findMatch(let range), .nativeFindMatch(let range):
            guard let selection = rendered.readerTextRange(for: range),
                let anchor = rendered.readingAnchor(at: selection.lowerBound)
            else { return nil }
            let caret = rendered.caretRect(for: selection.lowerBound)
            let endCaret = rendered.caretRect(for: selection.upperBound)
            let line = caret.minY == endCaret.minY ? caret.union(endCaret) : caret
            if case .centerSelection = target { return (anchor, line.midY - viewport.height / 2, line) }
            let top = line.minY < viewport.minY + 6 ? line.minY - 12
                : line.maxY > viewport.maxY - 6 ? line.maxY - viewport.height + 12
                : viewport.minY
            return (anchor, top, line)
        }
    }

    /// A running animation would keep moving the viewport after a newer jump.
    private func stopScrollAnimation() {
        guard animatingScroll else { return }
        animatingScroll = false
        let origin = scrollView.contentView.bounds.origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = true
            scrollView.contentView.animator().setBoundsOrigin(origin)
        }
    }

    private func scrollDirectly(top: CGFloat) {
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: max(0, top) - topInset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc func userWillScroll() {
        navigationID += 1
        guard pendingReveal != nil else { return }
        pendingReveal = nil
        anchor.moved(in: rendered, atY: viewport.minY)
        requestLayout()
    }

    func activateLink(_ url: URL) {
        if let fragment = readerDocumentFragment(in: url, documentURL: documentURL) {
            scroll(toAnchorID: fragment)
        } else {
            onOpenLink?(url)
        }
    }

    private func publishPosition() {
        // Geometry can be out of date while the installed document is still visible.
        guard isActive, installedDocument == document?.readerIdentity, let rendered else { return }
        let top = max(0, viewport.minY)
        let reading = rendered.readingAnchor(atY: top)
        var lower = 0
        var upper = sectionPositions.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sectionPositions[middle].y <= top + 12.5 { lower = middle + 1 } else { upper = middle }
        }
        let section = navigated?.section ?? (lower > 0 ? sectionPositions[lower - 1].id : nil)
        guard lastPosition?.0 != reading || lastPosition?.1 != section else { return }
        lastPosition = (reading, section)
        onPositionChange?(reading, section)
    }

    func table(at point: CGPoint) -> RenderedTable? {
        rendered?.tables.first { $0.isScrollable && $0.frame.contains(point) }
    }

    func semanticPoint(_ point: CGPoint) -> CGPoint {
        guard let table = table(at: point) else { return point }
        return CGPoint(x: point.x + (tableOffsets[table.id] ?? 0), y: point.y)
    }

    func scrollableTable(near point: CGPoint) -> RenderedTable? {
        scrollableTable(atY: point.y).flatMap { table in
            (table.frame.minX - 30 ... table.frame.maxX + 30).contains(point.x) ? table : nil
        }
    }

    private func scrollableTable(atY y: CGFloat) -> RenderedTable? {
        rendered?.tables.first { $0.isScrollable && y >= $0.frame.minY && y < $0.frame.maxY }
    }

    func visibleSelectionRect(_ rect: CGRect) -> CGRect {
        guard let table = scrollableTable(atY: rect.midY) else { return rect }
        return rect.offsetBy(dx: -(tableOffsets[table.id] ?? 0), dy: 0).intersection(table.frame)
    }

    private func revealHorizontally(_ rect: CGRect) {
        guard let table = scrollableTable(atY: rect.midY) else { return }
        let current = tableOffsets[table.id] ?? 0
        let leading = rect.minX - table.frame.minX
        let trailing = rect.maxX - table.frame.minX
        let target = leading < current || rect.width > table.frame.width ? leading - 10
            : trailing > current + table.frame.width ? trailing - table.frame.width + 10
            : current
        setTableOffset(target, for: table)
        guard let view = tableViews[table.id] else { return }
        // Store the offset the clip view will settle on. Its bounds notification
        // then reports no new offset and keeps the Find indicator.
        let clip = view.contentView
        let requested = CGRect(
            origin: CGPoint(x: tableOffsets[table.id] ?? 0, y: clip.bounds.minY), size: clip.bounds.size)
        setTableOffset(clip.constrainBoundsRect(requested).minX, for: table)
        view.applyOffset(tableOffsets[table.id] ?? 0)
    }

    private func updateTables(refresh: Bool = false) {
        guard let rendered else { return }
        let visible = viewport.insetBy(dx: 0, dy: -viewport.height * 0.75)
        var retained: Set<Int> = []
        for table in rendered.tables where table.isScrollable && table.frame.intersects(visible) {
            retained.insert(table.id)
            if !refresh, tableViews[table.id] != nil { continue }
            setTableOffset(tableOffsets[table.id] ?? 0, for: table)
            let view = tableViews[table.id] ?? ReaderTableScrollView(frame: .zero, scrollerClass: scrollerClass)
            if view.superview == nil {
                view.owner = self
                tableViews[table.id] = view
                canvas.addSubview(view, positioned: .below, relativeTo: nil)
            }
            view.install(table, offset: tableOffsets[table.id] ?? 0)
            setTableOffset(view.contentView.bounds.minX, for: table)
        }
        for id in tableViews.keys.filter({ !retained.contains($0) && $0 != canvas.draggedTableID }) {
            tableViews.removeValue(forKey: id)?.removeFromSuperview()
        }
    }

    private func removeTableViews() {
        for view in tableViews.values { view.removeFromSuperview() }
        tableViews.removeAll()
    }

    private func setTableOffset(_ offset: CGFloat, for table: RenderedTable) {
        let clamped = min(max(0, table.contentWidth - table.frame.width), max(0, offset))
        if clamped == 0 { tableOffsets.removeValue(forKey: table.id) } else { tableOffsets[table.id] = clamped }
    }

    func tableOffsetChanged(_ offset: CGFloat, table: RenderedTable) {
        let previous = tableOffsets[table.id]
        setTableOffset(offset, for: table)
        guard !adjusting else { return }
        // A table's clip view can post bounds notifications during a vertical
        // Find reveal. Only a new horizontal offset invalidates the indicator.
        if tableOffsets[table.id] != previous { find.finder.cancelFindIndicator() }
        updateImages()
        canvas.invalidateLinkCursors()
    }

    func scrollVertically(with event: NSEvent) { scrollView.scrollWheel(with: event) }

    func scrollForDrag(to point: CGPoint) -> Bool {
        var moved = false
        let oldTop = viewport.minY
        let delta = Self.dragDelta(point.y, from: viewport.minY, to: viewport.maxY)
        if delta != 0 {
            scrollDirectly(top: min(max(0, canvas.bounds.height - viewport.height), oldTop + delta))
            moved = oldTop != viewport.minY
            if moved { viewportChanged() }
        }
        if let table = scrollableTable(near: point), let tableView = tableViews[table.id] {
            let delta = Self.dragDelta(point.x, from: table.frame.minX, to: table.frame.maxX)
            if delta != 0 {
                let old = tableOffsets[table.id] ?? 0
                tableView.applyOffset(min(max(0, old + delta), table.contentWidth - table.frame.width))
                moved = moved || (tableOffsets[table.id] ?? 0) != old
            }
        }
        return moved
    }

    private static func dragDelta(_ value: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        let margin: CGFloat = 16
        if value < start + margin { return -min(75, (start + margin - value) * 0.6) }
        if value > end - margin { return min(75, (value - end + margin) * 0.6) }
        return 0
    }

    func setHighlightsNeedDisplay() {
        canvas.setNeedsDisplay(scrollView.contentView.bounds)
        for table in tableViews.values { table.tableCanvas.setNeedsDisplay(table.tableCanvas.visibleRect) }
    }

    @objc private func windowKeyChanged(_ notification: Notification) {
        if let window, notification.object as? NSWindow === window { setHighlightsNeedDisplay() }
    }

    func highlights(in dirtyRect: CGRect, table: RenderedTable? = nil) -> [(rects: [CGRect], color: CGColor)] {
        guard let rendered else { return [] }
        let selection = find.selection ?? canvas.selection
        guard (selection?.length ?? 0) > 0 || !customFind.ranges.isEmpty else { return [] }
        let documentRect = table.map { dirtyRect.offsetBy(dx: $0.frame.minX, dy: $0.frame.minY) } ?? dirtyRect
        guard let visible = rendered.textRange(intersectingVerticalRange: documentRect.minY..<documentRect.maxY)
        else { return [] }
        func rectangles(for match: KasumiMarkdown.TextRange) -> [CGRect] {
            guard match.lowerBound < visible.upperBound, match.upperBound > visible.lowerBound else { return [] }
            let clippedRange = KasumiMarkdown.TextRange(
                max(match.lowerBound, visible.lowerBound), min(match.upperBound, visible.upperBound))
            return rendered.selectionRects(for: clippedRange).filter {
                $0.intersects(documentRect) && (table != nil || scrollableTable(atY: $0.midY) == nil)
            }
        }
        var highlights: [(rects: [CGRect], color: CGColor)] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let selection, let range = rendered.readerTextRange(for: selection) {
                let color =
                    window?.isKeyWindow == false
                    ? NSColor.unemphasizedSelectedTextBackgroundColor : .selectedTextBackgroundColor
                let rects = rectangles(for: range)
                if !rects.isEmpty { highlights.append((rects, color.withAlphaComponent(1).cgColor)) }
            }
            guard let highlightIndex else { return }
            var matches: [CGRect] = []
            var current: [CGRect] = []
            for index in highlightIndex.candidates(in: rendered, verticalRange: documentRect.minY..<documentRect.maxY) {
                let rects = rectangles(for: customFind.ranges[index])
                if index == customFind.currentIndex { current.append(contentsOf: rects) }
                else { matches.append(contentsOf: rects) }
            }
            if !matches.isEmpty { highlights.append((matches, NSColor.systemYellow.withAlphaComponent(0.34).cgColor)) }
            if !current.isEmpty { highlights.append((current, NSColor.systemOrange.withAlphaComponent(0.55).cgColor)) }
        }
        return highlights
    }

    package var readerViewportDiagnostics: ReaderViewportDiagnostics {
        let rect = viewport.intersection(CGRect(origin: .zero, size: rendered?.size ?? .zero))
        return ReaderViewportDiagnostics(
            documentSize: rendered?.size, viewport: rect, viewportHeight: viewport.height,
            isLayingOut: layoutTask != nil, installations: installations, layoutMilliseconds: layoutMilliseconds,
            idlePreparationMilliseconds: warmupMilliseconds, isFullyMeasured: rendered?.hasEstimatedGeometry == false,
            isViewportMeasured: rendered.map { !$0.needsLayout(in: rect) } ?? false,
            hasCurrentImageQueue: images.isTracking(rendered))
    }

    package func scrollReaderViewport(toY top: CGFloat) {
        userWillScroll()
        scrollDirectly(top: top)
        viewportChanged()
    }

    package func captureReaderViewport() -> NSBitmapImageRep? {
        let rect = viewport.intersection(canvas.bounds)
        guard !rect.isEmpty, let image = canvas.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        canvas.cacheDisplay(in: rect, to: image)
        return image
    }
}

package struct ReaderViewportDiagnostics {
    package let documentSize: CGSize?
    package let viewport: CGRect
    package let viewportHeight: CGFloat
    package let isLayingOut: Bool
    package let installations: Int
    package let layoutMilliseconds: Double?
    package let idlePreparationMilliseconds: Double?
    package let isFullyMeasured: Bool
    package let isViewportMeasured: Bool
    package let hasCurrentImageQueue: Bool
}
#endif
