import Foundation
import FrolothMarkdown
import SwiftUI
import Synchronization

public struct NativeReaderRenderConfiguration: Equatable, Sendable {
    let typography: NativeReaderTypography
    let baseSize: CGFloat
    let locale: Locale
    let colorScheme: ColorScheme
    let fontContext: Font.Context
    let width: CGFloat
    let displayScale: CGFloat
    /// The revision of the translated model, or 0 for the original model.
    public let model: Int
    let resources: NativeReaderResources

    public init(
        typography: NativeReaderTypography, baseSize: CGFloat, locale: Locale, colorScheme: ColorScheme,
        fontContext: Font.Context, width: CGFloat, displayScale: CGFloat, model: Int = 0,
        resources: NativeReaderResources = .standard
    ) {
        self.typography = typography
        self.baseSize = baseSize
        self.locale = locale
        self.colorScheme = colorScheme
        self.fontContext = fontContext
        self.width = width
        self.displayScale = displayScale
        self.model = model
        self.resources = resources
    }

    /// Renders `blocks` off the main actor. Pass `translation` when `blocks` is a translated model of the article
    /// (with `model` set to its revision). The rendered article then carries the speech language of each run and
    /// the translation, which copy and VoiceOver read while it is on screen.
    public func render(
        _ blocks: ReadingBlocks, images: [String: NativeReaderImageFile], codeHighlights: NativeReaderCodeHighlights,
        translation: NativeReaderTranslation? = nil
    ) -> NativeReaderRenderedArticle {
        let renderer = renderer(images: images, codeHighlights: codeHighlights)
        let rendered = renderer.render(blocks, width: width)
        let text = translation?.addingSpeechLanguages(to: rendered.text) ?? rendered.text
        return NativeReaderRenderedArticle(configuration: self, text: text, sections: rendered.sections,
                                           images: images, bitmapBytes: renderer.mathBitmapBytes,
                                           translation: translation)
    }

    /// Whether `other` draws the same way and differs at most in `model`. Overlays of matching content then keep
    /// their views when the text changes, such as on each revision of a streaming translation.
    func matchesAppearance(of other: Self) -> Bool {
        typography == other.typography && baseSize == other.baseSize && locale == other.locale
            && colorScheme == other.colorScheme && fontContext == other.fontContext && width == other.width
            && displayScale == other.displayScale && resources == other.resources
    }

    func renderer(
        images: [String: NativeReaderImageFile], codeHighlights: NativeReaderCodeHighlights
    ) -> NativeReaderRenderer {
        NativeReaderRenderer(typography: typography, baseSize: baseSize, locale: locale, colorScheme: colorScheme,
                             fontContext: fontContext, images: images, displayScale: displayScale,
                             codeHighlights: codeHighlights, resources: resources)
    }
}

// The worker owns the renderer and its mutable buffers. Each view installs the frozen text and its
// read-only attachment data into its own storage on the main actor.
public final class NativeReaderRenderedArticle: @unchecked Sendable {
    public let configuration: NativeReaderRenderConfiguration
    let text: NSAttributedString
    let sections: [NativeReaderImageSection]
    public let images: [String: NativeReaderImageFile]
    public let bitmapBytes: Int
    /// The translation that `text` shows, or `nil` for the original. Copy, VoiceOver and the host read it, so
    /// they match the text on screen until the next render is installed.
    public let translation: NativeReaderTranslation?

    init(configuration: NativeReaderRenderConfiguration, text: NSAttributedString, sections: [NativeReaderImageSection],
         images: [String: NativeReaderImageFile], bitmapBytes: Int, translation: NativeReaderTranslation? = nil) {
        self.configuration = configuration
        self.text = text
        self.sections = sections
        self.images = images
        self.bitmapBytes = bitmapBytes
        self.translation = translation
    }
}
