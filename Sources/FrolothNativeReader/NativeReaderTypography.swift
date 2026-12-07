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

public struct NativeReaderTypography: Equatable, Sendable {
    public enum Family: String, Sendable { case serif, sansSerif }
    public enum LineSpacing: String, Sendable {
        case narrow, normal, wide

        var multiple: CGFloat {
            switch self {
            case .narrow: 1.55
            case .normal: 1.75
            case .wide: 1.95
            }
        }
    }

    public static let defaultBodySize: CGFloat = 17

    var family: Family = .serif
    var textSizeScale: CGFloat = 1
    var lineSpacing: LineSpacing = .normal

    public init(family: Family = .serif, textSizeScale: CGFloat = 1, lineSpacing: LineSpacing = .normal) {
        self.family = family
        self.textSizeScale = textSizeScale
        self.lineSpacing = lineSpacing
    }

    func font(
        size: CGFloat, bold: Bool, italic: Bool, monospaced: Bool, context: Font.Context
    ) -> CTFont {
        let design: Font.Design = monospaced ? .monospaced : (family == .serif ? .serif : .default)
        let font = Font.system(size: size, weight: bold ? .bold : .regular, design: design)
        let resolved = (italic ? font.italic() : font).resolve(in: context).ctFont
        guard design == .serif else { return resolved }

        // Use a Korean serif before the system cascade when the system provides it.
        let korean = CTFontDescriptorCreateWithNameAndSize("AppleMyungjo" as CFString, 0)
        let fallback = CTFontCopyDefaultCascadeListForLanguages(resolved, nil) as? [CTFontDescriptor] ?? []
        let attributes = [kCTFontCascadeListAttribute: [korean] + fallback] as CFDictionary
        return CTFontCreateCopyWithAttributes(resolved, size, nil, CTFontDescriptorCreateWithAttributes(attributes))
    }
}

struct NativeReaderInlineStyle: Hashable {
    var scale: CGFloat = 1
    var baseline: CGFloat = 0
    var bold = false
    var italic = false
    var struck = false
    var monospaced = false
    var code = false
    var link = false
    var muted = false
    var fixedTypography = false
    /// The address that the run opens.
    var url: URL?
}

struct NativeReaderFontKey: Hashable {
    let size: CGFloat
    let usesSerif: Bool
    let bold: Bool
    let italic: Bool
    let monospaced: Bool
}

struct NativeReaderParagraphKey: Hashable {
    let alignment: NSTextAlignment
    let fixedTypography: Bool
    let compact: Bool
    let firstLine: CGFloat
    let indent: CGFloat
    let hasPrefix: Bool

    func style(typography: NativeReaderTypography, baseSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        style.lineBreakStrategy = .hangulWordPriority
        style.lineHeightMultiple = fixedTypography ? 1.25 : typography.lineSpacing.multiple
        style.paragraphSpacing = compact ? 0 : baseSize * 0.5
        style.firstLineHeadIndent = firstLine
        style.headIndent = indent
        if hasPrefix { style.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
        return style
    }
}

extension NativeReaderRenderer {
    func textAlignment(_ alignment: ReadingTable.Alignment?) -> NSTextAlignment {
        switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        case nil: .natural
        }
    }
}
