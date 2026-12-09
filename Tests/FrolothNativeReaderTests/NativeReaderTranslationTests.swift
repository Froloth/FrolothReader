import FrolothMarkdown
@testable import FrolothNativeReader
import SwiftUI
import Testing

#if os(macOS)
import AppKit
#endif

@MainActor
struct NativeReaderTranslationTests {
    private func configuration(width: CGFloat = 220, model: Int = 0) -> NativeReaderRenderConfiguration {
        NativeReaderRenderConfiguration(
            typography: .init(), baseSize: 17, locale: Locale(identifier: "en_US"), colorScheme: .light,
            fontContext: EnvironmentValues().fontResolutionContext, width: width, displayScale: 2, model: model
        )
    }

    private func render(
        _ markdown: String, width: CGFloat = 220, model: Int = 0, translation: NativeReaderTranslation? = nil
    ) -> NativeReaderRenderedArticle {
        let blocks = ReadingBlocks(markdown: markdown) { _ in nil }
        return configuration(width: width, model: model)
            .render(blocks, images: [:], codeHighlights: .init(), translation: translation)
    }

    private func slots(in text: NSAttributedString) -> [(offset: Int, slot: NativeReaderOverlaySlot)] {
        var result: [(offset: Int, slot: NativeReaderOverlaySlot)] = []
        NativeReaderOverlaySlot.enumerate(in: text) { result.append(($0, $1)) }
        return result
    }

    // MARK: - Translation metadata

    @Test func translationSortsMergesAndFindsTranslatedUnits() {
        let translation = NativeReaderTranslation(
            sourceLanguage: "en", targetLanguage: "ko", translatedRanges: [30..<40, 10..<20, 15..<25, 50..<50]
        )
        #expect(translation.translatedRanges == [10..<25, 30..<40])
        #expect(translation.isTranslated(range: 12..<13))
        #expect(translation.isTranslated(range: 0..<11))
        #expect(!translation.isTranslated(range: 25..<30))
        #expect(translation.isTranslated(range: 35..<35))
        #expect(!translation.isTranslated(range: 40..<40))
        #expect(translation.language(of: 31..<33) == "ko")
        #expect(translation.language(of: 0..<5) == "en")
        #expect(NativeReaderTranslation(targetLanguage: "ko").language(of: 0..<5) == nil)
    }

    @Test func translatedRenderCarriesSpeechLanguagesAndTranslation() throws {
        let markdown = "# Title\n\nBody text."
        let body = try #require(markdown.utf8.firstIndex(of: UInt8(ascii: "B")))
        let start = markdown.utf8.distance(from: markdown.utf8.startIndex, to: body)
        let translation = NativeReaderTranslation(
            sourceLanguage: "en", targetLanguage: "ko", translatedRanges: [start..<markdown.utf8.count]
        )
        let original = render(markdown)
        let translated = render(markdown, model: 1, translation: translation)
        #expect(original.translation == nil)
        #expect(translated.translation == translation)

        var originalLanguages = 0
        original.text.enumerateAttribute(.readerSpeechLanguage, in: NSRange(location: 0, length: original.text.length)) {
            value, _, _ in if value != nil { originalLanguages += 1 }
        }
        #expect(originalLanguages == 0)

        let string = translated.text.string as NSString
        let title = string.range(of: "Title").location
        let bodyText = string.range(of: "Body").location
        #expect(translated.text.attribute(.readerSpeechLanguage, at: title, effectiveRange: nil) as? String == "en")
        #expect(translated.text.attribute(.readerSpeechLanguage, at: bodyText, effectiveRange: nil) as? String == "ko")

        let runs = NativeReaderAccessibleRun.runs(in: translated.text, resources: .standard)
        let heading = try #require(runs.first { if case .heading = $0.kind { true } else { false } })
        let paragraph = try #require(runs.first { $0.label == "Body text." })
        #expect(heading.language(in: translated.text, translation: translation) == "en")
        #expect(paragraph.language(in: translated.text, translation: translation) == "ko")
        #expect(paragraph.language(in: translated.text, translation: nil) == nil)
    }

    @Test func visibleTextGivesTableCellsAndCodeAsPlainText() throws {
        let prepared = render("Intro.\n\n| Name | Value |\n| --- | --- |\n| A | 1 |\n\n```\nlet x = 1\n```")
        let text = NativeReaderAccessibleRun.visibleText(
            in: prepared.text, range: NSRange(location: 0, length: prepared.text.length)
        )
        #expect(text.contains("Intro."))
        #expect(text.contains("Name\tValue\nA\t1"))
        #expect(text.contains("let x = 1"))
        #expect(!text.contains("\u{FFFC}"))

        let table = try #require(slots(in: prepared.text).compactMap { entry -> NativeReaderTableLayout? in
            if case let .table(grid) = entry.slot.overlay.content { grid } else { nil }
        }.first)
        let cells = ReadingTableCellRange(rows: 1...1, columns: 1...1)
        #expect(table.visibleText(cells: cells) == "1")
    }

    // MARK: - Overlay reuse

    @Test func overlayReuseRequiresMatchingContent() throws {
        let table = "| Name | Value |\n| --- | --- |\n| A | 1 |"
        let first = try #require(slots(in: render(table).text).first?.slot.overlay)
        let again = try #require(slots(in: render(table, model: 2).text).first?.slot.overlay)
        let changed = try #require(slots(in: render("| Name | Value |\n| --- | --- |\n| B | 2 |").text).first?.slot.overlay)
        let code = try #require(slots(in: render("```\nlet x = 1\n```").text).first?.slot.overlay)
        let sameCode = try #require(slots(in: render("```\nlet x = 1\n```", model: 3).text).first?.slot.overlay)
        let otherCode = try #require(slots(in: render("```\nlet y = 2\n```").text).first?.slot.overlay)

        guard case let .table(lhs) = first.content, case let .table(rhs) = again.content,
              case let .table(other) = changed.content else {
            Issue.record("Expected table overlays")
            return
        }
        #expect(lhs.matchesContent(of: rhs))
        #expect(!lhs.matchesContent(of: other))
        #expect(NativeReaderMountedOverlays.canReuse(first, for: again))
        #expect(!NativeReaderMountedOverlays.canReuse(first, for: changed))
        #expect(NativeReaderMountedOverlays.canReuse(code, for: sameCode))
        #expect(!NativeReaderMountedOverlays.canReuse(code, for: otherCode))
        #expect(!NativeReaderMountedOverlays.canReuse(code, for: first))
    }

    @Test func configurationMatchesAppearanceAcrossModelsOnly() {
        #expect(configuration(model: 0).matchesAppearance(of: configuration(model: 7)))
        #expect(!configuration(width: 220).matchesAppearance(of: configuration(width: 300)))
    }

    #if os(macOS)
    /// A Mac host in an offscreen window, so TextKit lays out a viewport and the overlays mount.
    private func makeHost(
        overlays: NativeReaderMountedOverlays, height: CGFloat = 700
    ) -> (NSWindow, NativeReaderHost) {
        let frame = CGRect(x: 0, y: 0, width: 320, height: height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NativeReaderHost(overlays: overlays)
        host.frame = frame
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func install(_ prepared: NativeReaderRenderedArticle, in host: NativeReaderHost) {
        host.textView.textStorage?.setAttributedString(prepared.text)
        host.textView.layoutSubtreeIfNeeded()
    }

    @Test func translationRevisionKeepsMountedOverlayViews() throws {
        let table = "| Name | Value |\n| --- | --- |\n| A | 1 |"
        let original = render("Short.\n\n\(table)", width: 320)
        // A translation revision replaces the paragraph before the table. The translated model keeps the UTF-8
        // source ranges ("번역" has the 6 bytes of "Short."), but the slot moves in the displayed UTF-16 text.
        let revised = render("번역\n\n\(table)", width: 320, model: 1)
        let overlays = NativeReaderMountedOverlays()
        let (window, host) = makeHost(overlays: overlays)
        defer { window.close() }

        overlays.replace(with: original.text, keepOffsets: false)
        install(original, in: host)
        let oldOffset = try #require(slots(in: original.text).first?.offset)
        let mounted = try #require(host.overlay(at: oldOffset))

        overlays.replace(with: revised.text, keepOffsets: true, keepViews: true)
        let newSlot = try #require(slots(in: revised.text).first)
        let newOffset = newSlot.offset
        #expect(newSlot.slot.sourceRange == slots(in: original.text).first?.slot.sourceRange)
        #expect(newOffset != oldOffset)
        #expect(overlays.view(at: newOffset) === mounted)
        #expect(mounted.superview != nil)
        install(revised, in: host)
        #expect(host.overlay(at: newOffset) === mounted)

        // A new appearance, or a table whose cells changed, mounts a new view.
        overlays.replace(with: revised.text, keepOffsets: true)
        #expect(overlays.view(at: newOffset) == nil)
        #expect(mounted.superview == nil)
        let remounted = try #require(host.overlay(at: newOffset))
        let changed = render("번역\n\n| Name | Value |\n| --- | --- |\n| B | 2 |", width: 320, model: 2)
        overlays.replace(with: changed.text, keepOffsets: true, keepViews: true)
        #expect(overlays.view(at: newOffset) == nil)
        #expect(remounted.superview == nil)
    }

    @Test func translatedSelectionCopiesVisiblePlainText() throws {
        let markdown = "Intro **bold** text.\n\n| Name | Value |\n| --- | --- |\n| A | 1 |"
        let original = render(markdown, width: 320)
        let (window, host) = makeHost(overlays: NativeReaderMountedOverlays())
        defer { window.close() }
        install(original, in: host)
        var copied: [NativeReaderCopyRequest] = []
        host.navigation.actions = NativeReaderActions(
            blocks: ReadingBlocks(markdown: markdown) { _ in nil }, copy: { copied.append($0) }, open: { _, _ in }
        )
        host.textView.setSelectedRange(NSRange(location: 0, length: original.text.length))

        #expect(NativeReaderCopy.copy(from: host.textView))
        guard case .quote = copied.last else {
            Issue.record("The original copies Markdown")
            return
        }

        host.navigation.translation = NativeReaderTranslation(
            sourceLanguage: "en", targetLanguage: "ko", translatedRanges: [0..<markdown.utf8.count]
        )
        #expect(NativeReaderCopy.copy(from: host.textView))
        guard case let .plainText(text) = copied.last else {
            Issue.record("A translation copies plain text")
            return
        }
        #expect(text.contains("Intro bold text."))
        #expect(!text.contains("**"))
        #expect(text.contains("Name\tValue\nA\t1"))
    }

    @Test func translationReplacementKeepsReadingLineVisible() async throws {
        // Paragraphs of equal UTF-8 length keep their source ranges in the "translation", as a translated model does.
        let paragraphs = (0..<300).map { String(format: "Paragraph %03d holds a few words of reading text.", $0) }
        let markdown = paragraphs.joined(separator: "\n\n")
        let translatedMarkdown = paragraphs.map { $0.uppercased() }.joined(separator: "\n\n")
        let original = render(markdown, width: 320)
        let translated = render(translatedMarkdown, width: 320, model: 1, translation: NativeReaderTranslation(
            sourceLanguage: "en", targetLanguage: "ko", translatedRanges: [0..<translatedMarkdown.utf8.count]
        ))
        let (window, host) = makeHost(overlays: NativeReaderMountedOverlays(), height: 500)
        defer { window.close() }
        let position = NativeReaderPosition()
        host.position = position
        install(original, in: host)
        position.textChanged()
        await position.open(StartStore(), header: NullHeader())
        #expect(!host.isArticleHidden)

        // Read far into the article.
        let target = (original.text.string as NSString).range(of: "Paragraph 200").location
        let manager = try #require(host.textView.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let line = try #require(host.textView.frame(of: NSRange(location: target, length: 1), forAccessibility: false))
        position.navigate { host.scrollArticle(to: line.minY + host.textView.textContainerOrigin.y) }
        position.scrolled()
        let sourceBefore = try #require(position.visibleSourceOffset())

        // Without a time budget, a step still lays out past the remapped top line before it places it.
        let budget = NativeReaderPosition.layoutBudget
        NativeReaderPosition.layoutBudget = .zero
        defer { NativeReaderPosition.layoutBudget = budget }
        position.textWillChange(replacingWith: translated.text)
        host.textView.textStorage?.setAttributedString(translated.text)
        position.textChanged()

        // The reader places the remapped line in the same step, so the article never hides or jumps.
        #expect(!host.isArticleHidden)
        #expect(position.visibleSourceOffset() == sourceBefore)
    }
    #endif
}

#if os(macOS)
@MainActor
private final class StartStore: NativeReaderPositionStore {
    func load() async -> Double { 0 }
    func save(_ position: Double) {}
    func flush() {}
}

@MainActor
private final class NullHeader: NativeReaderPositionDelegate {
    func setHeadings(_ headings: [ReadingHeading]) {}
    func setCurrentHeading(_ id: Int?) {}
    func setHeadingJump(_ jump: @escaping (Int) -> Void) {}
    func updateScroll(_ distance: CGFloat) {}
    func updateProgress(_ fraction: Double?) {}
}
#endif
