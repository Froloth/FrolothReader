import Foundation
import FrolothMarkdown

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NSAttributedString.Key {
    static let readerHeading = NSAttributedString.Key("NativeReaderHeading")
    static let readerFormula = NSAttributedString.Key("NativeReaderFormula")
    static let readerImageAlt = NSAttributedString.Key("NativeReaderImageAlt")
    static let readerRepeatedImageCaption = NSAttributedString.Key("NativeReaderRepeatedImageCaption")
}

struct NativeReaderAccessibleRun {
    enum Kind {
        case text, heading(Int), link(URL, original: Bool), image(URL?), overlay(NativeReaderOverlay.Content)
    }

    let range: NSRange
    let label: String
    let kind: Kind

    var link: (url: URL, original: Bool)? {
        switch kind {
        case let .link(url, original): (url, original)
        case let .image(url?): (url, false)
        default: nil
        }
    }

    @MainActor
    static func runs(in text: NSAttributedString, resources: NativeReaderResources) -> [Self] {
        let string = text.string as NSString
        var result: [Self] = []
        var start = 0
        while start < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: start, length: 0))
            let heading = text.attribute(.readerHeading, at: start, effectiveRange: nil) as? Int
            if let heading {
                let label = spokenText(in: text, string: string, range: paragraph)
                if !label.isEmpty { result.append(Self(range: paragraph, label: label, kind: .heading(heading))) }
            }
            var offset = paragraph.location
            while offset < NSMaxRange(paragraph) {
                let run = run(in: text, string: string, at: offset, paragraph: paragraph, resources: resources)
                if !run.label.isEmpty, heading == nil || run.isInteractive {
                    result.append(run)
                }
                offset = NSMaxRange(run.range)
            }
            start = NSMaxRange(paragraph)
        }
        return result
    }

    private var isInteractive: Bool {
        switch kind {
        case .text, .heading: false
        case .link, .image, .overlay: true
        }
    }

    @MainActor private static func run(
        in text: NSAttributedString, string: NSString, at offset: Int, paragraph: NSRange,
        resources: NativeReaderResources
    ) -> Self {
        let keys: [NSAttributedString.Key] = [.link, .readerImageAlt, .attachment, .readerRepeatedImageCaption]
        var values: [NSAttributedString.Key: Any] = [:]
        var end = NSMaxRange(paragraph)
        for key in keys {
            var range = NSRange()
            values[key] = text.attribute(key, at: offset, longestEffectiveRange: &range, in: paragraph)
            end = min(end, NSMaxRange(range))
        }
        let range = NSRange(location: offset, length: end - offset)
        if values[.readerRepeatedImageCaption] != nil { return Self(range: range, label: "", kind: .text) }
        let url = values[.link] as? URL
        if let slot = values[.attachment] as? NativeReaderOverlaySlot {
            let content = slot.overlay.content
            switch content {
            case let .image(image):
                let label = image.alt.isEmpty && url != nil ? resources.text("Link") : image.alt
                return Self(range: range, label: label, kind: .image(url))
            case .table: return Self(range: range, label: resources.text("Table"), kind: .overlay(content))
            case .code:
                let label = text.attribute(.readerFormula, at: offset, effectiveRange: nil) as? String
                return Self(range: range, label: label ?? resources.text("Code"), kind: .overlay(content))
            case .mermaid: return Self(range: range, label: resources.text("Diagram"), kind: .overlay(content))
            case .math: break
            }
        }
        let label = spokenText(in: text, string: string, range: range)
        if values[.readerImageAlt] != nil { return Self(range: range, label: label, kind: .image(url)) }
        if let url {
            let original = text.attribute(.readerOriginal, at: offset, effectiveRange: nil) != nil
            return Self(range: range, label: label, kind: .link(url, original: original))
        }
        return Self(range: range, label: label, kind: .text)
    }

    @MainActor
    static func spokenText(in text: NSAttributedString, range: NSRange) -> String {
        spokenText(in: text, string: text.string as NSString, range: range)
    }

    @MainActor
    private static func spokenText(in text: NSAttributedString, string: NSString, range: NSRange) -> String {
        var result = ""
        text.enumerateAttributes(in: range) { values, part, _ in
            if let formula = values[.readerFormula] as? String {
                result += formula
            } else if let alt = values[.readerImageAlt] as? String {
                result += alt
            } else if let slot = values[.attachment] as? NativeReaderOverlaySlot,
                      case let .image(image) = slot.overlay.content {
                result += image.alt
            } else {
                result += string.substring(with: part).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class NativeReaderAccessibility {
    private var elements: [NativeReaderAccessibleElement]?

    func invalidate() { elements = nil }

    func children(of view: NativeReaderText, overlays: NativeReaderMountedOverlays? = nil) -> [Any] {
        if elements == nil {
            let resources = view.reader?.actions?.resources ?? .standard
            elements = NativeReaderAccessibleRun.runs(in: view.displayedText, resources: resources).map {
                #if os(iOS)
                if case let .overlay(.table(grid)) = $0.kind {
                    return NativeReaderTableAccessibility(view: view, run: $0, grid: grid)
                }
                #endif
                return NativeReaderAccessibleElement(view: view, run: $0)
            }
        }
        #if os(macOS)
        return (elements ?? []).map { element -> Any in
            if case .overlay = element.run.kind, let overlay = overlays?.view(at: element.run.range.location) {
                return overlay
            }
            return element
        }
        #else
        return elements ?? []
        #endif
    }
}

#if os(macOS)
@MainActor
final class NativeReaderAccessibleElement: NSAccessibilityElement {
    private let frameProvider: @MainActor @Sendable () -> NSRect
    private let press: @MainActor @Sendable () -> Bool
    private let canPress: Bool
    let run: NativeReaderAccessibleRun

    init(view: NativeReaderText, run: NativeReaderAccessibleRun) {
        frameProvider = { [weak view] in
            guard let view, let window = view.window,
                  let frame = view.frame(of: run.range, forAccessibility: true) else { return .zero }
            return window.convertToScreen(view.convert(frame, to: nil))
        }
        press = { [weak view] in
            guard let view else { return false }
            return run.activate(in: view)
        }
        canPress = run.canPress
        self.run = run
        super.init()
        setAccessibilityParent(view)
        setAccessibilityElement(true)
        setAccessibilityLabel(run.label)
        switch run.kind {
        case let .heading(level):
            setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
            setAccessibilityValue(level)
        case let .link(url, _), let .image(url?):
            setAccessibilityRole(.link)
            setAccessibilityURL(url)
            setAccessibilityEnabled(true)
        case .image: setAccessibilityRole(.image)
        default: setAccessibilityRole(.staticText)
        }
        if let item = NativeReaderCopyItem.at(run.range.location, in: view.displayedText) {
            setAccessibilityCustomActions(view.copyCommands(for: item).map(\.accessibilityAction))
        }
    }

    nonisolated override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [frameProvider] in frameProvider() }
    }

    nonisolated override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [press] in press() }
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformPress) { return canPress }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}
#else
class NativeReaderAccessibleElement: UIAccessibilityElement {
    private(set) weak var view: NativeReaderText?
    let run: NativeReaderAccessibleRun
    private var mountedOverlay: NativeReaderOverlayScrollView? {
        (view as? NativeReaderHost)?.overlays?.view(at: run.range.location)
    }
    var overlayOffset: CGFloat { mountedOverlay?.horizontalOffset ?? 0 }

    init(view: NativeReaderText, run: NativeReaderAccessibleRun) {
        self.view = view
        self.run = run
        super.init(accessibilityContainer: view)
        accessibilityLabel = run.label
        switch run.kind {
        case let .heading(level):
            accessibilityTraits = [.staticText, .header]
            accessibilityAttributedLabel = NSAttributedString(
                string: run.label, attributes: [.accessibilityTextHeadingLevel: level]
            )
        case .link: accessibilityTraits = .link
        case let .image(url): accessibilityTraits = url == nil ? .image : [.image, .link]
        case let .overlay(.code(code)):
            accessibilityLabel = code.text.isEmpty ? run.label : code.text
            accessibilityTraits = .staticText
        case let .overlay(.mermaid(diagram)):
            accessibilityLabel = diagram.accessibilityLabel
            accessibilityTraits = .image
        case .overlay: break
        case .text: accessibilityTraits = .staticText
        }
        if let item = NativeReaderCopyItem.at(run.range.location, in: view.displayedText) {
            accessibilityCustomActions = view.copyCommands(for: item).map(\.accessibilityAction)
        }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
        get { mountedOverlay?.frame ?? view?.frame(of: run.range, forAccessibility: true) ?? .zero }
        set {}
    }

    override func accessibilityElementDidBecomeFocused() {
        view?.scrollRangeToVisible(run.range)
    }

    override func accessibilityActivate() -> Bool {
        guard let view else { return false }
        return run.activate(in: view)
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .left || direction == .right else { return false }
        return mountedOverlay?.accessibilityScroll(direction) ?? false
    }
}
#endif

extension NativeReaderAccessibleRun {
    @MainActor
    func activate(in view: NativeReaderText) -> Bool {
        if let link {
            guard let reader = view.reader else { return false }
            reader.activate(link.url, original: link.original)
            return true
        }
        if case .overlay = kind {
            view.scrollRangeToVisible(range)
            return true
        }
        return false
    }

    var canPress: Bool {
        switch kind {
        case .link, .image(.some), .overlay: true
        default: false
        }
    }
}

extension NativeReaderTableLayout {
    func cellIndex(row: Int, column: Int) -> Int? {
        cells.firstIndex { $0.rows.contains(row) && $0.columns.contains(column) }
    }

    func headers(on axis: ReadingTableRow.HeaderAxis, at track: Int? = nil) -> [Int] {
        headerIndices.filter { index in
            let cell = cells[index]
            guard cell.headerAxis == axis else { return false }
            guard let track else { return true }
            return (axis == .column ? cell.columns : cell.rows).contains(track)
        }
    }
}
