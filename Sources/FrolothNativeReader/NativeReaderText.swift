import CoreText
import FrolothMarkdown
import FrolothMarkdownImage
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A text view of the reader: the article, or the text of a table cell, a caption or a code block.
/// It copies Markdown, reports link activation, and on Mac it takes the keys that move between links.
#if os(macOS)
class NativeReaderText: NSTextView {
    /// The overlay text that the view shows. It is `nil` for the article.
    var content: NSAttributedString?
    private var focused: (range: NSRange, text: NSAttributedString)?

    var displayedText: NSAttributedString { textStorage ?? NSAttributedString() }
    var textOrigin: CGPoint { textContainerOrigin }
    var selection: NSRange { selectedRange() }

    override func copy(_ sender: Any?) {
        if !NativeReaderCopy.copy(from: self) { super.copy(sender) }
    }

    /// A right click on inline math adds Copy Source and Copy Image for its TeX to the menu. A right click on the
    /// text of a code block or a table cell adds the same actions for the whole item. The paragraph keeps its flow.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let hit = [index, index - 1].first { candidate in
            candidate >= 0 && formulaItem(at: NSRange(location: candidate, length: 1)) != nil
                && frame(of: NSRange(location: candidate, length: 1))?.insetBy(dx: -4, dy: -4).contains(point) == true
        }
        let item = hit.flatMap { formulaItem(at: NSRange(location: $0, length: 1)) } ?? copyOverlay?.copyItem
        guard let item else { return menu }
        let commands = copyCommands(for: item).map(\.menuItem)
        let result = menu ?? NSMenu()
        // The item actions follow the system Copy, so Copy Source reads as the copy of the whole item.
        if let copy = result.items.firstIndex(where: { $0.action == #selector(NSText.copy(_:)) }) {
            for (offset, command) in commands.enumerated() { result.insertItem(command, at: copy + 1 + offset) }
        } else {
            for (offset, command) in commands.enumerated() { result.insertItem(command, at: offset) }
            result.insertItem(.separator(), at: commands.count)
        }
        return result
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        guard let url = link as? URL else { return }
        let original = textStorage?.attribute(.readerOriginal, at: charIndex, effectiveRange: nil) != nil
        reader?.activate(url, original: original)
    }

    override func keyDown(with event: NSEvent) {
        guard let navigation = reader, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 48: // Tab
            let forward = !event.modifierFlags.contains(.shift)
            if navigation.moveFocus(forward: forward) { return }
            if forward { window?.selectNextKeyView(self) } else { window?.selectPreviousKeyView(self) }
        case 36, 76: // Return, Enter
            if !navigation.activateFocus() { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        reader?.clearFocus()
        super.mouseDown(with: event)
    }

    /// Shows the keyboard focus on a link with the accent and paper colors, and restores the link it leaves.
    func showFocus(_ range: NSRange?) {
        guard let storage = textStorage else { return }
        if let focused, NSMaxRange(focused.range) <= storage.length {
            focused.text.enumerateAttributes(in: NSRange(location: 0, length: focused.text.length)) { values, run, _ in
                storage.setAttributes(values, range: NSRange(location: focused.range.location + run.location,
                                                             length: run.length))
            }
        }
        focused = nil
        guard let range, NSMaxRange(range) <= storage.length,
              let resources = reader?.actions?.resources else { return }
        focused = (range, storage.attributedSubstring(from: range))
        storage.addAttributes([.backgroundColor: resources.color(.accent),
                               .foregroundColor: resources.color(.background)], range: range)
    }
}
#else
class NativeReaderText: UITextView {
    var content: NSAttributedString?

    // `attributedText` returns a copy of the whole storage, and layout reads the length on every pass.
    var displayedText: NSAttributedString { textStorage }
    var textOrigin: CGPoint { CGPoint(x: textContainerInset.left, y: textContainerInset.top) }
    var selection: NSRange { selectedRange }

    override func copy(_ sender: Any?) {
        if !NativeReaderCopy.copy(from: self) { super.copy(sender) }
    }
}

/// Sends link taps to the reader. The system link menu stays for web links.
final class NativeReaderLinkDelegate: NSObject, UITextViewDelegate {
    static let shared = NativeReaderLinkDelegate()

    func textView(
        _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
        guard case let .link(url) = textItem.content, let reader = textView as? NativeReaderText else { return nil }
        let original = reader.textStorage.attribute(.readerOriginal, at: textItem.range.location,
                                                    effectiveRange: nil) != nil
        return UIAction { [weak reader] _ in reader?.reader?.activate(url, original: original) }
    }

    func textView(
        _ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu
    ) -> UITextItem.MenuConfiguration? {
        switch textItem.content {
        case let .link(url):
            return NativeReaderLink.accepts(url) ? UITextItem.MenuConfiguration(menu: defaultMenu) : nil
        case .textAttachment:
            // A long press on inline math offers Copy Source and Copy Image for its TeX. The paragraph keeps its flow.
            guard let text = textView as? NativeReaderText, let item = text.formulaItem(at: textItem.range)
            else { return nil }
            return UITextItem.MenuConfiguration(menu: UIMenu(children: text.copyCommands(for: item).map(\.action)))
        default:
            return nil
        }
    }
}
#endif

/// Applies only to the article text view. Tables and code blocks use separate overlay views.
private final class NativeReaderLineBreaks: NSObject, NSTextLayoutManagerDelegate {
    @MainActor static let shared = NativeReaderLineBreaks()

    func textLayoutManager(
        _ layout: NSTextLayoutManager, shouldBreakLineBefore location: any NSTextLocation, hyphenating: Bool
    ) -> Bool {
        guard let storage = (layout.textContentManager as? NSTextContentStorage)?.textStorage else { return true }
        let offset = layout.offset(from: layout.documentRange.location, to: location)
        guard ReadingLineBreak.joinsSuffix(in: storage.mutableString, at: offset) else { return true }
        return storage.attribute(.readerFixedTypography, at: offset, effectiveRange: nil) != nil
            || storage.attribute(.readerFixedTypography, at: offset - 1, effectiveRange: nil) != nil
    }
}

extension NativeReaderText {
    func prepareArticle() {
        #if os(iOS)
        // Keep the document header below the navigation bar even when the article is too short to scroll.
        contentInsetAdjustmentBehavior = .always
        #endif
        prepareLinks()
        textLayoutManager?.delegate = NativeReaderLineBreaks.shared
    }

    static func overlay(showing content: NSAttributedString) -> NativeReaderText {
        let text = NativeReaderText(usingTextLayoutManager: true)
        text.content = content
        text.prepareLinks()
        return text
    }

    /// Links keep the colors of the text. Activation goes to the reader.
    func prepareLinks() {
        #if os(macOS)
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        displaysLinkToolTips = false
        #else
        linkTextAttributes = [:]
        delegate = NativeReaderLinkDelegate.shared
        #endif
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let start = content.location(layout.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    #if os(iOS)
    func layOut(through range: NSRange) {
        guard let layout = textLayoutManager, let end = textRange(range)?.endLocation,
              let whole = NSTextRange(location: layout.documentRange.location, end: end) else { return }
        layout.ensureLayout(for: whole)
        layoutIfNeeded()
    }
    #endif

    /// The frame of a character range in the coordinates of the view. It lays out the range.
    func frame(of range: NSRange, forAccessibility: Bool = false) -> CGRect? {
        guard let layout = textLayoutManager, let textRange = textRange(range) else { return nil }
        if forAccessibility, layout.textViewportLayoutController.viewportRange?.contains(textRange) != true,
           let preceding = NSTextRange(location: layout.documentRange.location, end: textRange.endLocation) {
            // Reconcile viewport estimates with the measured heights before asking for screen geometry.
            layout.ensureLayout(for: preceding)
            layout.textViewportLayoutController.layoutViewport()
        } else {
            layout.ensureLayout(for: textRange)
        }
        var result: CGRect?
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            result = result?.union(frame) ?? frame
            return true
        }
        return result?.offsetBy(dx: textOrigin.x, dy: textOrigin.y)
    }
}

extension NativeReaderText {
    /// The copy actions of the inline formula that the text draws as an attachment at `range`, or `nil`.
    /// The model finds the TeX by the source range of the run, so mounting a view costs nothing.
    func formulaItem(at range: NSRange) -> NativeReaderCopyItem? {
        guard range.length > 0 else { return nil }
        let text = displayedText
        guard range.location >= 0, range.location < text.length,
              text.attribute(.attachment, at: range.location, effectiveRange: nil) is NativeReaderOverlaySlot == false
        else { return nil }
        return NativeReaderCopyItem.at(range.location, in: text)
    }
}

extension NativeReaderPlatformView {
    /// The reader that holds this view.
    var reader: NativeReaderNavigation? {
        sequence(first: self, next: \.superview).lazy
            .compactMap { ($0 as? NativeReaderNavigating)?.navigation }.first
    }
}

// MARK: - NativeReaderSpeech.swift

extension NSAttributedString.Key {
    /// The block's UTF-8 source range, shared by all runs in its displayed paragraph.
    static let readerSpeechSource = NSAttributedString.Key("NativeReaderSpeechSource")
}

@MainActor
final class NativeReaderSpeech {
    private var sources: [Range<Int>] = []
    private var blockRanges: [NSRange: NSRange]?
    private var highlights: [NSTextRange] = []

    /// Clears the display ranges before text changes. The current source identity survives the edit.
    func reset(in view: NativeReaderText) {
        blockRanges = nil
        show([], in: view)
    }

    /// Updates the highlight and returns the first range to reveal when a new utterance starts.
    func update(_ sources: [Range<Int>], in view: NativeReaderText) -> NSRange? {
        let moved = self.sources != sources
        guard moved || (blockRanges == nil && !sources.isEmpty) else { return nil }
        self.sources = sources
        guard !sources.isEmpty else {
            show([], in: view)
            return nil
        }
        if blockRanges == nil {
            let text = view.displayedText
            var ranges: [NSRange: NSRange] = [:]
            let all = NSRange(location: 0, length: text.length)
            text.enumerateAttribute(.readerSpeechSource, in: all) { value, range, _ in
                if let source = value as? NSValue { ranges[source.rangeValue] = range }
            }
            blockRanges = ranges
        }
        let ranges = sources.compactMap { blockRanges?[NSRange($0)] }
        show(ranges.compactMap(view.textRange), in: view)
        return moved ? ranges.first : nil
    }

    private func show(_ ranges: [NSTextRange], in view: NativeReaderText) {
        guard !ranges.isEmpty || !highlights.isEmpty, let manager = view.textLayoutManager else { return }
        let color = (view.reader?.actions?.resources ?? .standard).color(.raisedBackground)
        manager.renderingAttributesValidator = { manager, fragment in
            for range in ranges {
                if let intersection = fragment.rangeInElement.intersection(range), !intersection.isEmpty {
                    manager.addRenderingAttribute(.backgroundColor, value: color, for: intersection)
                }
            }
        }
        for range in highlights { manager.removeRenderingAttribute(.backgroundColor, for: range) }
        for range in ranges { manager.addRenderingAttribute(.backgroundColor, value: color, for: range) }
        highlights = ranges
        #if os(macOS)
        view.needsDisplay = true
        #else
        view.setNeedsDisplay()
        #endif
    }
}
