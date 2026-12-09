import FrolothMarkdown
@testable import FrolothNativeReader
import SwiftUI
import Testing

@MainActor
struct NativeReaderTests {
    private func render(
        _ markdown: String, resources: NativeReaderResources = .standard
    ) -> NativeReaderRenderedArticle {
        let configuration = NativeReaderRenderConfiguration(
            typography: .init(), baseSize: 17, locale: .current, colorScheme: .light,
            fontContext: EnvironmentValues().fontResolutionContext, width: 220, displayScale: 2,
            resources: resources
        )
        let blocks = ReadingBlocks(markdown: markdown) { _ in nil }
        return configuration.render(blocks, images: [:], codeHighlights: .init())
    }

    @Test func tableReservesSpaceAndCopiesOriginalSource() throws {
        let source = "| Name | Value |\n| --- | --- |\n| A | 1 |"
        let prepared = render(source)
        var slots: [NativeReaderOverlaySlot] = []
        NativeReaderOverlaySlot.enumerate(in: prepared.text) { _, slot in slots.append(slot) }
        let slot = try #require(slots.first)
        #expect(slots.count == 1)
        #expect(slot.bounds.height > 0)
        #expect(slot.bounds.width <= 220)
        let navigation = NativeReaderNavigation()
        var copied: String?
        navigation.actions = NativeReaderActions(blocks: ReadingBlocks(markdown: source) { _ in nil }, copy: {
            if case let .source(value) = $0 { copied = value }
        }, open: { _, _ in })
        #expect(slot.overlay.content.copyItem(range: slot.sourceRange)?.copySource(in: navigation) == true)
        #expect(copied == source)
    }

    @Test func textKitPlacesAttachmentAndSpeechFollowsSource() throws {
        let prepared = render("First paragraph.\n\n| Column |\n| --- |\n| Cell |")
        let text = NativeReaderText(usingTextLayoutManager: true)
        text.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        #if os(macOS)
        text.textStorage?.setAttributedString(prepared.text)
        #else
        text.attributedText = prepared.text
        #endif
        let manager = try #require(text.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        var frame: CGRect?
        NativeReaderOverlaySlot.enumerate(in: prepared.text) { offset, _ in
            frame = NativeReaderOverlaySlot.frame(at: offset, in: manager)
        }
        #expect(try #require(frame).height > 0)
        let source = try #require(prepared.text.attribute(.readerSpeechSource, at: 0, effectiveRange: nil) as? NSValue)
        let speech = NativeReaderSpeech()
        let ranges = [source.rangeValue.location..<NSMaxRange(source.rangeValue)]
        #expect(speech.update(ranges, in: text)?.location == 0)
        #expect(speech.update(ranges, in: text) == nil)
        speech.reset(in: text)
        #expect(speech.update(ranges, in: text) == nil)
    }

    @Test func exportsFormulaWithoutClipboard() async throws {
        let png = try #require(await NativeReaderBitmap.renderedPNG(source: "x^2", kind: .math))
        #expect(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
    }

    @Test func deniedImageUsesHostLabelAndInvalidDimensionsAreRejected() {
        let resources = NativeReaderResources(color: { _ in .black }, label: { _, _ in "Unavailable test image" })
        let prepared = render("![Alt](images/example.png)", resources: resources)
        #expect(prepared.text.string.contains("Unavailable test image"))
        #expect(NativeReaderImageFile(id: "bad", intrinsicSize: .zero, isSVG: false,
                                      modificationDate: nil, resolveFile: { nil }) == nil)
    }

    @Test func positionLoadsFromHostAndDeliversHeadings() async throws {
        let host = PositionHost()
        let position = NativeReaderPosition()
        let headings = ReadingBlocks(markdown: "# Section") { _ in nil }.tableOfContents
        position.show(headings: headings)
        await position.open(host, header: host)
        #expect(host.loaded)
        #expect(host.headings == headings)
        let id = try #require(headings.first?.id)
        let jump = try #require(host.jump)
        jump(id)
        #expect(host.selected == id)
        position.flush(waiting: true)
        #expect(host.flushed)
    }

    @Test func translatedParagraphRestoresOriginalSourceAnchor() {
        let original = NSMutableAttributedString(string: "Title\nLong paragraph")
        let translated = NSMutableAttributedString(string: "제목\n문단")
        for text in [original, translated] {
            let second = (text.string as NSString).range(of: "\n").location + 1
            text.addAttribute(.readerSource, value: NSValue(range: NSRange(location: 10, length: 8)),
                              range: NSRange(location: second, length: text.length - second))
        }
        let anchor = NativeReaderTextAnchor(offset: 8, distance: 4).remapped(from: original, to: translated)
        #expect(anchor.offset == 3)
        #expect(anchor.distance == 0)
    }

    @Test func deferredPositionLayoutPausesWhileUserScrollsAndSkipsDuplicateHeaderUpdates() async throws {
        let longMarkdown = (1...80).map { "Paragraph \($0) with enough words to create a long article body." }
            .joined(separator: "\n\n")
        let prepared = render(longMarkdown)
        let navHost = FakeNavigatingHost(text: prepared.text)
        let delegate = PositionHost(initial: 0)
        let position = NativeReaderPosition()
        position.attach(navHost)
        await position.open(delegate, header: delegate)

        position.updateHeader()
        position.updateHeader()
        #expect(delegate.progressUpdates == 1)

        navHost.isUserScrolling = true
        navHost.currentOffset = 120
        position.scrolled()
        position.advance()
        try await Task.sleep(for: .milliseconds(350))
        #expect(navHost.updateScrollRangeCalls == 0)
        #expect(navHost.scrollCalls == 0)

        navHost.isUserScrolling = false
        let deadline = ContinuousClock.now + .seconds(3)
        while delegate.savedPositions.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(!delegate.savedPositions.isEmpty)
        #expect(navHost.updateScrollRangeCalls > 0)
    }
}

@MainActor
private final class FakeNavigatingHost: NativeReaderNavigating {
    let navigation = NativeReaderNavigation()
    var display: (any NativeReaderDisplay)?
    let articleText = NativeReaderText(usingTextLayoutManager: true)
    var headerInset: CGFloat = 0
    var currentOffset: CGFloat = 0
    var isArticleHidden = false
    var isUserScrolling = false
    var scrollCalls = 0
    var updateScrollRangeCalls = 0

    init(text: NSAttributedString) {
        articleText.frame = CGRect(x: 0, y: 0, width: 220, height: 600)
        #if os(macOS)
        articleText.textContainer?.containerSize = CGSize(width: 220, height: CGFloat.greatestFiniteMagnitude)
        articleText.textStorage?.setAttributedString(text)
        #else
        articleText.textContainer.size = CGSize(width: 220, height: CGFloat.greatestFiniteMagnitude)
        articleText.attributedText = text
        #endif
        navigation.host = self
    }

    var readingRect: CGRect { CGRect(x: 0, y: currentOffset, width: 220, height: 600) }
    var articleHeight: CGFloat {
        max(1200, ceil(articleText.textLayoutManager?.usageBoundsForTextContainer.maxY ?? 1200))
    }

    func scrollArticle(to top: CGFloat) {
        scrollCalls += 1
        currentOffset = top
    }

    func overlay(at offset: Int) -> NativeReaderOverlayScrollView? { nil }

    func updateScrollRange() {
        updateScrollRangeCalls += 1
    }
}

@MainActor
private final class PositionHost: NativeReaderPositionDelegate, NativeReaderPositionStore {
    let initial: Double
    var loaded = false
    var flushed = false
    var headings: [ReadingHeading] = []
    var selected: Int?
    var jump: ((Int) -> Void)?
    var savedPositions: [Double] = []
    var progressUpdates = 0

    init(initial: Double = 0.4) { self.initial = initial }

    func load() async -> Double {
        loaded = true
        return initial
    }

    func save(_ position: Double) { savedPositions.append(position) }
    func flush() { flushed = true }
    func setHeadings(_ headings: [ReadingHeading]) { self.headings = headings }
    func setCurrentHeading(_ id: Int?) { selected = id }
    func setHeadingJump(_ jump: @escaping (Int) -> Void) { self.jump = jump }
    func updateScroll(_ distance: CGFloat) {}
    func updateProgress(_ fraction: Double?) { progressUpdates += 1 }
}
