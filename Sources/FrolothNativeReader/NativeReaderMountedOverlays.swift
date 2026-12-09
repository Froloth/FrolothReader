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

@MainActor
final class NativeReaderMountedOverlays {
    private var slots: [(offset: Int, slot: NativeReaderOverlaySlot)] = []
    private var views: [Int: NativeReaderOverlayScrollView] = [:]
    private var horizontalOffsets: [Range<Int>: CGFloat] = [:]
    private var lastViewport: (visible: CGRect, origin: CGPoint, lower: Int, upper: Int)?

    func invalidateViewport() { lastViewport = nil }

    /// Takes the slots of new article text. `keepOffsets` keeps the horizontal scroll of each item.
    /// `keepViews` keeps each mounted view whose item has the same source range and draws the same content in the
    /// new text, such as a code block or a table that a translation revision leaves alone. The view then stays on
    /// screen instead of flickering through an unmount and a mount.
    func replace(with text: NSAttributedString, keepOffsets: Bool, keepViews: Bool = false) {
        var newSlots: [(offset: Int, slot: NativeReaderOverlaySlot)] = []
        NativeReaderOverlaySlot.enumerate(in: text) { newSlots.append(($0, $1)) }
        guard keepViews else {
            for (offset, slot) in slots { unmount(offset, slot: slot) }
            if !keepOffsets { horizontalOffsets.removeAll() }
            slots = newSlots
            lastViewport = nil
            return
        }
        var pool: [Range<Int>: [(slot: NativeReaderOverlaySlot, view: NativeReaderOverlayScrollView)]] = [:]
        for (offset, slot) in slots {
            guard let view = views.removeValue(forKey: offset) else { continue }
            horizontalOffsets[slot.sourceRange] = view.horizontalOffset
            pool[slot.sourceRange, default: []].append((slot, view))
        }
        if !keepOffsets { horizontalOffsets.removeAll() }
        var nextViews: [Int: NativeReaderOverlayScrollView] = [:]
        for (newOffset, newSlot) in newSlots {
            guard var bucket = pool[newSlot.sourceRange],
                  let match = bucket.firstIndex(where: { Self.canReuse($0.slot.overlay, for: newSlot.overlay) })
            else { continue }
            nextViews[newOffset] = bucket.remove(at: match).view
            pool[newSlot.sourceRange] = bucket
        }
        for entry in pool.values.joined() {
            entry.view.showImages(in: nil)
            entry.view.removeFromSuperview()
        }
        slots = newSlots
        views = nextViews
        lastViewport = nil
    }

    /// Whether a mounted view of `old` can show `new` without a change.
    static func canReuse(_ old: NativeReaderOverlay, for new: NativeReaderOverlay) -> Bool {
        guard old.size == new.size else { return false }
        switch (old.content, new.content) {
        case let (.image(lhs), .image(rhs)):
            return lhs.file == rhs.file && lhs.targetPixelWidth == rhs.targetPixelWidth && lhs.link == rhs.link
        case let (.code(lhs), .code(rhs)):
            return lhs.display == rhs.display
        case (.mermaid, .mermaid), (.math, .math):
            // A diagram and a formula draw their source, which a translation keeps.
            return true
        case let (.table(lhs), .table(rhs)):
            return lhs.matchesContent(of: rhs)
        default:
            return false
        }
    }
    func patch(_ edits: [NativeReaderTextEdit]) {
        for edit in edits.reversed() {
            var updated: [Int: NativeReaderOverlayScrollView] = [:]
            slots = slots.compactMap { offset, slot in
                if NSLocationInRange(offset, edit.range) {
                    unmount(offset, slot: slot)
                    return nil
                }
                let newOffset = edit.move(offset)
                updated[newOffset] = views[offset]
                return (newOffset, slot)
            }
            views = updated
            NativeReaderOverlaySlot.enumerate(in: edit.text) { slots.append((edit.range.location + $0, $1)) }
        }
        lastViewport = nil
    }

    /// - Parameter anchor: On iPhone, overlays go right above this view, below the scroll edge effect.
    func update(
        in textView: NativeReaderPlatformTextView, layer: NativeReaderPlatformView,
        visible: CGRect, origin: CGPoint, display: (any NativeReaderDisplay)?,
        above anchor: NativeReaderPlatformView? = nil
    ) {
        guard !slots.isEmpty, let manager = textView.textLayoutManager, let content = manager.textContentManager,
              let range = manager.textViewportLayoutController.viewportRange else { return }
        let start = manager.documentRange.location
        let lower = content.offset(from: start, to: range.location)
        let upper = content.offset(from: start, to: range.endLocation)
        if let lastViewport, lastViewport.visible == visible, lastViewport.origin == origin,
           lastViewport.lower == lower, lastViewport.upper == upper { return }
        var hasUnresolved = false
        var windowVisible: CGRect?
        for (offset, slot) in slots {
            guard offset >= lower, offset < upper else {
                unmount(offset, slot: slot)
                continue
            }
            guard let frame = NativeReaderOverlaySlot.frame(at: offset, in: manager) else {
                hasUnresolved = true
                unmount(offset, slot: slot)
                continue
            }
            let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
            guard rect.intersects(visible) else {
                unmount(offset, slot: slot)
                continue
            }
            let overlay = views[offset] ?? slot.makeView()
            overlay.place(in: layer.convert(rect, from: textView))
            if views[offset] == nil {
                #if os(iOS)
                if let anchor, anchor.superview === layer {
                    layer.insertSubview(overlay, aboveSubview: anchor)
                } else {
                    layer.addSubview(overlay)
                }
                #else
                layer.addSubview(overlay)
                #endif
                overlay.horizontalOffset = horizontalOffsets[slot.sourceRange, default: 0]
                views[offset] = overlay
            }
            if slot.overlay.content.needsImageVisibility {
                let targetVisible = windowVisible ?? textView.convert(visible, to: nil)
                windowVisible = targetVisible
                overlay.showImages(in: targetVisible, display: display)
            }
        }
        lastViewport = hasUnresolved ? nil : (visible, origin, lower, upper)
    }

    private func unmount(_ offset: Int, slot: NativeReaderOverlaySlot) {
        guard let view = views.removeValue(forKey: offset) else { return }
        horizontalOffsets[slot.sourceRange] = view.horizontalOffset
        view.showImages(in: nil)
        view.removeFromSuperview()
    }
    func remove() {
        for (offset, slot) in slots { unmount(offset, slot: slot) }
        lastViewport = nil
    }
    func view(at offset: Int) -> NativeReaderOverlayScrollView? { views[offset] }
}

// MARK: - Copy Source and Copy Image

/// What the context menu of an item copies. The item shows no control while idle. A long press on iPhone, a
/// right click on Mac, the edit menu of its text, and the VoiceOver actions of the item offer these actions.
/// - Copy Source puts the original source of the item on the pasteboard as plain text.
/// - Copy Image puts the whole rendered item on the pasteboard as an image. the host receives the render request.
/// The model finds the source when the action runs, so mounting costs nothing.
struct NativeReaderCopyItem {
    /// The UTF-8 source range of the item.
    let range: Range<Int>
    /// The kind of an item to draw from its source: a table, a diagram or a formula.
    var imageKind: NativeReaderBitmap.Kind?
    /// The local file of a regular image.
    var imageFile: NativeReaderImageFile?

    /// The item that the slot or the inline formula at `offset` of the displayed text copies, or `nil`.
    static func at(_ offset: Int, in text: NSAttributedString) -> Self? {
        guard offset >= 0, offset < text.length else { return nil }
        if let slot = text.attribute(.attachment, at: offset, effectiveRange: nil) as? NativeReaderOverlaySlot {
            return slot.overlay.content.copyItem(range: slot.sourceRange)
        }
        let isFormula = text.attribute(.readerFormula, at: offset, effectiveRange: nil) != nil
        let isImage = text.attribute(.readerImageAlt, at: offset, effectiveRange: nil) != nil
        guard isFormula || isImage,
              let value = text.attribute(.readerSource, at: offset, effectiveRange: nil) as? NSValue
        else { return nil }
        let source = value.rangeValue
        return Self(range: source.location..<NSMaxRange(source), imageKind: isFormula ? .math : nil)
    }

    /// Puts the original source on the pasteboard as plain text. It returns `false` when the model has none.
    @MainActor
    @discardableResult
    func copySource(in reader: NativeReaderNavigation?) -> Bool {
        guard let actions = reader?.actions else { return false }
        let blocks = actions.blocks
        let source = blocks.copySource(at: range) ?? blocks.markdown(in: range)
        guard !source.isEmpty else { return false }
        actions.copy(.source(source))
        return true
    }

    /// Puts the whole rendered item on the pasteboard as an image. The result lands after the drawing ends.
    @MainActor
    func copyImage(in reader: NativeReaderNavigation?) {
        guard let actions = reader?.actions else { return }
        if let imageFile {
            actions.copy(.imageFile(imageFile))
        } else if let imageKind, let source = actions.blocks.copySource(at: range) {
            actions.copy(.rendered(source, imageKind))
        }
    }

    /// The commands of the item, in menu order. `reader` is read when a command runs.
    @MainActor
    func commands(resources supplied: NativeReaderResources? = nil,
                  reader: @escaping @MainActor () -> NativeReaderNavigation?) -> [NativeReaderCopyCommand] {
        let resources = supplied ?? reader()?.actions?.resources ?? .standard
        var result: [NativeReaderCopyCommand] = []
        result.append(NativeReaderCopyCommand(title: resources.text("Copy Source"), symbol: "doc.plaintext") {
            copySource(in: reader())
        })
        if imageFile != nil || imageKind != nil {
            result.append(NativeReaderCopyCommand(title: resources.text("Copy Image"), symbol: "photo") {
                copyImage(in: reader())
                return true
            })
        }
        return result
    }
}

/// One copy action of an item, with the name that menus and VoiceOver show.
struct NativeReaderCopyCommand {
    let title: String
    let symbol: String
    /// Returns `true` when the action started or finished.
    let run: @MainActor () -> Bool

    #if os(macOS)
    @MainActor
    var menuItem: NSMenuItem {
        let action = NativeReaderMenuAction(run: run)
        let item = NSMenuItem(title: title, action: #selector(NativeReaderMenuAction.perform(_:)), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return item
    }

    @MainActor
    var accessibilityAction: NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: title) { MainActor.assumeIsolated { run() } }
    }
    #else
    @MainActor
    var action: UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol)) { _ in _ = run() }
    }

    @MainActor
    var accessibilityAction: UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: title) { _ in run() }
    }
    #endif
}

extension NativeReaderOverlay.Content {
    /// The copy actions of the item that has `range`. A code block copies its source. A table, a diagram and
    /// a formula copy their source and their image. A regular image copies its image.
    func copyItem(range: Range<Int>) -> NativeReaderCopyItem? {
        switch self {
        case let .code(code):
            guard !code.text.isEmpty else { return nil }
            let isFormula = code.display.attribute(.readerFormula, at: 0, effectiveRange: nil) != nil
            let isMermaid = code.language?.lowercased() == "mermaid"
            let kind: NativeReaderBitmap.Kind? = isFormula ? .math : (isMermaid ? .mermaid : nil)
            return NativeReaderCopyItem(range: range, imageKind: kind)
        case .table: return NativeReaderCopyItem(range: range, imageKind: .table)
        case .mermaid: return NativeReaderCopyItem(range: range, imageKind: .mermaid)
        case .math: return NativeReaderCopyItem(range: range, imageKind: .math)
        case let .image(image): return NativeReaderCopyItem(range: range, imageFile: image.file)
        }
    }
}

extension NativeReaderPlatformView {
    /// The overlay of a code block, table, diagram, formula or image that holds this view, if it copies.
    var copyOverlay: NativeReaderOverlayScrollView? {
        sequence(first: self, next: \.superview).lazy
            .compactMap { $0 as? NativeReaderOverlayScrollView }.first { $0.copyItem != nil }
    }

    /// The copy commands of an item. The view that runs them finds the reader.
    @MainActor
    func copyCommands(for item: NativeReaderCopyItem) -> [NativeReaderCopyCommand] {
        item.commands { [weak self] in self?.reader }
    }
}

extension NativeReaderOverlayScrollView {
    /// Makes the copy actions of the item available in its context menu and in VoiceOver.
    func installCopy(_ item: NativeReaderCopyItem?, resources: NativeReaderResources) {
        guard let item, copyItem == nil else { return }
        copyItem = item
        #if os(macOS)
        let menu = NSMenu()
        let commands = item.commands(resources: resources) { [weak self] in self?.reader }
        for command in commands { menu.addItem(command.menuItem) }
        self.menu = menu
        setAccessibilityCustomActions(commands.map(\.accessibilityAction))
        #else
        addInteraction(UIContextMenuInteraction(delegate: self))
        #endif
    }
}

#if os(macOS)
/// Runs a menu item of an item's copy command. The menu item keeps it alive.
final class NativeReaderMenuAction: NSObject {
    private let run: @MainActor () -> Bool

    init(run: @escaping @MainActor () -> Bool) { self.run = run }

    @MainActor @objc func perform(_ sender: Any?) { _ = run() }
}
#else
extension NativeReaderOverlayScrollView: UIContextMenuInteractionDelegate {
    /// A long press on the text of a code block or a table cell keeps the text menu, which adds the copy
    /// actions. A long press anywhere else on the item, such as its padding, a diagram, a formula or an image,
    /// opens this menu. A nested item, such as an image in a table cell, opens its own menu.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let views = sequence(first: hitTest(location, with: nil) ?? self, next: \.superview).prefix { $0 !== self }
        guard let item = copyItem,
              !views.contains(where: { $0 is NativeReaderText || $0 is NativeReaderOverlayScrollView })
        else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: copyCommands(for: item).map(\.action))
        }
    }
}
#endif
