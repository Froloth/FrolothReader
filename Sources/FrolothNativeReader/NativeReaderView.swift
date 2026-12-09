import SwiftUI

#if os(macOS)
public typealias NativeReaderColor = NSColor
private typealias NativeReaderRepresentable = NSViewRepresentable
#else
public typealias NativeReaderColor = UIColor
private typealias NativeReaderRepresentable = UIViewRepresentable
#endif

/// Displays a prepared article. Supply original source ranges to highlight speech during translation.
///
/// A new `prepared` article of the same appearance that differs only in `model`, such as a revision of a
/// streaming or cached translation, replaces the text in place: the reading line stays, and overlays whose
/// content did not change keep their views.
public struct NativeReaderSurface: View {
    let prepared: NativeReaderRenderedArticle?
    let sideInset: CGFloat
    let images: [String: NativeReaderImageFile]
    let codeHighlights: NativeReaderCodeHighlights
    let actions: NativeReaderActions
    let position: NativeReaderPosition
    let speechSources: [Range<Int>]
    let display: (any NativeReaderDisplay)?
    let headerSlot: NativeReaderHeader

    public init(
        prepared: NativeReaderRenderedArticle?, sideInset: CGFloat, images: [String: NativeReaderImageFile],
        codeHighlights: NativeReaderCodeHighlights, actions: NativeReaderActions, position: NativeReaderPosition,
        speechSources: [Range<Int>], display: (any NativeReaderDisplay)? = nil, headerSlot: NativeReaderHeader
    ) {
        self.prepared = prepared
        self.sideInset = sideInset
        self.images = images
        self.codeHighlights = codeHighlights
        self.actions = actions
        self.position = position
        self.speechSources = speechSources
        self.display = display
        self.headerSlot = headerSlot
    }

    public var body: some View {
        NativeReaderTextView(prepared: prepared, sideInset: sideInset, images: images, codeHighlights: codeHighlights,
                             actions: actions, position: position, speechSources: speechSources,
                             display: display, headerSlot: headerSlot)
    }
}

private struct NativeReaderTextView: NativeReaderRepresentable {
    let prepared: NativeReaderRenderedArticle?
    let sideInset: CGFloat
    let images: [String: NativeReaderImageFile]
    let codeHighlights: NativeReaderCodeHighlights
    let actions: NativeReaderActions
    let position: NativeReaderPosition
    let speechSources: [Range<Int>]
    let display: (any NativeReaderDisplay)?
    let headerSlot: NativeReaderHeader

    @MainActor
    final class Coordinator {
        var installed: NativeReaderRenderedArticle?
        var configuration: NativeReaderRenderConfiguration? { installed?.configuration }
        var imageSections: [NativeReaderImageSection] = []
        var images: [String: NativeReaderImageFile] = [:]
        var pendingImages: [String: NativeReaderImageFile]?
        var imageTask: Task<Void, Never>?
        let overlays = NativeReaderMountedOverlays()
        let speech = NativeReaderSpeech()

        func cancelImagePatch() {
            imageTask?.cancel()
            imageTask = nil
            pendingImages = nil
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// A header of another height, such as one with a translated title, keeps the line at the top of the article.
    private func updateHeaderInset(of view: NativeReaderHost, context: Context) {
        let inset = headerSlot.inset
        guard view.headerInset != inset else { return }
        guard context.coordinator.configuration != nil else {
            position.keepingPosition { view.headerInset = inset }
            return
        }
        position.textWillChange()
        position.keepingPosition { view.headerInset = inset }
        position.textChanged(by: [])
    }

    private func renderedText(_ context: Context) -> NSAttributedString? {
        let coordinator = context.coordinator
        guard let prepared, coordinator.installed !== prepared else { return nil }
        let reflow = coordinator.configuration != nil
        let modelChanged = reflow && coordinator.configuration?.model != prepared.configuration.model
        // Only the model changed, such as on a translation revision, so overlays that draw the same keep their views.
        let keepViews = reflow && coordinator.configuration?.matchesAppearance(of: prepared.configuration) == true
        position.textWillChange(replacingWith: modelChanged ? prepared.text : nil)
        coordinator.cancelImagePatch()
        coordinator.installed = prepared
        coordinator.imageSections = prepared.sections
        coordinator.images = prepared.images
        coordinator.overlays.replace(with: prepared.text, keepOffsets: reflow, keepViews: keepViews)
        return prepared.text
    }

    private func patchImages(_ context: Context, in view: NativeReaderHost) {
        let coordinator = context.coordinator
        let previous = coordinator.images
        guard coordinator.pendingImages != images else { return }
        coordinator.cancelImagePatch()
        guard let configuration = coordinator.configuration, images != previous else { return }
        let sections = coordinator.imageSections
        let translation = coordinator.installed?.translation
        let logRender = actions.logRender
        let worker = Task.detached(priority: .userInitiated) { [images, codeHighlights] in
            let start = ContinuousClock.now
            let renderer = configuration.renderer(images: images, codeHighlights: codeHighlights)
            var updated = sections
            var edits: [NativeReaderTextEdit] = []
            var shift = 0
            for (index, section) in sections.enumerated() {
                if Task.isCancelled { break }
                updated[index].range.location += shift
                guard section.paths.contains(where: { images[$0] != previous[$0] }) else { continue }
                let (rendered, _) = renderer.render(section.content, width: configuration.width)
                let length = rendered.length - (section.endsArticle ? 1 : 0)
                var text = rendered.attributedSubstring(from: NSRange(location: 0, length: length))
                if let translation { text = translation.addingSpeechLanguages(to: text) }
                edits.append(NativeReaderTextEdit(range: section.range, text: text))
                shift += length - section.range.length
                updated[index].range.length = length
            }
            logRender("lateImageRender", start)
            return ImagePatch(sections: updated, edits: edits)
        }
        coordinator.pendingImages = images
        coordinator.imageTask = Task { [weak coordinator, weak view, images] in
            let patch = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let coordinator, let view else { return }
            let interval = view.display?.beginReaderInterval("patchImages")
            defer { interval?() }
            coordinator.imageTask = nil
            coordinator.pendingImages = nil
            coordinator.images = images
            coordinator.imageSections = patch.sections
            guard !patch.edits.isEmpty else { return }
            coordinator.overlays.patch(patch.edits)
            coordinator.speech.reset(in: view.articleText)
            view.navigation.reset()
            view.patch(patch.edits)
            view.scheduleOverlays()
        }
    }

    // As with the initial render, only frozen attributed strings cross back from the worker.
    private struct ImagePatch: @unchecked Sendable {
        let sections: [NativeReaderImageSection]
        let edits: [NativeReaderTextEdit]
    }

    private func updateSpeech(in view: NativeReaderHost, context: Context) {
        let speech = context.coordinator.speech
        if let range = speech.update(speechSources, in: view.articleText) {
            position.navigate { view.navigation.revealSpeech(range) }
        }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> NativeReaderHost {
        let interval = display?.beginReaderInterval("makeHost")
        defer { interval?() }
        let host = NativeReaderHost(overlays: context.coordinator.overlays)
        host.position = position
        return host
    }

    static func dismantleNSView(_ view: NativeReaderHost, coordinator: Coordinator) {
        coordinator.cancelImagePatch()
    }

    func updateNSView(_ view: NativeReaderHost, context: Context) {
        let interval = display?.beginReaderInterval("updateHost")
        view.display = display
        updateHeaderInset(of: view, context: context)
        let textView = view.textView
        let inset = CGSize(width: sideInset, height: 22)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let sameArticle = context.coordinator.configuration != nil
        view.navigation.actions = actions
        if let text = renderedText(context) {
            let install = display?.beginReaderInterval("installText")
            defer { install?() }
            let selection = textView.selectedRanges
            context.coordinator.speech.reset(in: textView)
            view.navigation.reset()
            view.navigation.translation = context.coordinator.installed?.translation
            view.articleAccessibility.invalidate()
            textView.textStorage?.setAttributedString(text)
            if sameArticle, selection.allSatisfy({ NSMaxRange($0.rangeValue) <= text.length }) {
                textView.selectedRanges = selection
            }
            assert(textView.textLayoutManager != nil)
            position.textChanged()
            view.syncOverlaysNow()
        }
        patchImages(context, in: view)
        interval?()
        updateSpeech(in: view, context: context)
        view.scheduleOverlays()
    }
    #else
    func makeUIView(context: Context) -> NativeReaderHost {
        let interval = display?.beginReaderInterval("makeHost")
        defer { interval?() }
        let textView = NativeReaderHost(usingTextLayoutManager: true)
        textView.navigation.host = textView
        textView.prepareArticle()
        textView.overlays = context.coordinator.overlays
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainer.lineFragmentPadding = 0
        textView.position = position
        return textView
    }

    static func dismantleUIView(_ view: NativeReaderHost, coordinator: Coordinator) {
        coordinator.cancelImagePatch()
    }

    func updateUIView(_ view: NativeReaderHost, context: Context) {
        let interval = display?.beginReaderInterval("updateHost")
        view.display = display
        updateHeaderInset(of: view, context: context)
        view.headerView = headerSlot.install?(view, -view.headerInset)
        let inset = UIEdgeInsets(top: 22, left: sideInset, bottom: 22, right: sideInset)
        if view.textContainerInset != inset { view.textContainerInset = inset }
        let sameArticle = context.coordinator.configuration != nil
        view.navigation.actions = actions
        if let text = renderedText(context) {
            let install = display?.beginReaderInterval("installText")
            defer { install?() }
            let selection = view.selectedRange
            // While the header shows (the article is at or above its top), the reader keeps that scroll offset.
            let headerScroll = sameArticle && view.scrollOffset <= 0 ? view.scrollOffset : nil
            context.coordinator.speech.reset(in: view)
            view.navigation.reset()
            view.navigation.translation = context.coordinator.installed?.translation
            view.articleAccessibility.invalidate()
            if sameArticle { headerSlot.replacingText?(true, view) }
            // UIKit draws the new text at an offset from its layout when the text changes far down the article
            // (iPhone, iOS 27.2). Starting at the top as a new article does lets `textChanged` place the line.
            if sameArticle, headerScroll == nil {
                position.keepingPosition { view.scrollArticle(to: -view.headerInset) }
            }
            view.attributedText = text
            if sameArticle, NSMaxRange(selection) <= text.length { view.selectedRange = selection }
            assert(view.textLayoutManager != nil)
            position.textChanged()
            if let headerScroll {
                position.keepingPosition { view.scrollArticle(to: max(-view.headerInset, headerScroll)) }
            }
            if sameArticle { headerSlot.replacingText?(false, view) }
            view.syncOverlaysNow()
        }
        patchImages(context, in: view)
        interval?()
        updateSpeech(in: view, context: context)
        view.scheduleOverlays()
    }
    #endif
}
