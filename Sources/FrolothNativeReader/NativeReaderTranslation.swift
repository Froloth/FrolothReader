import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Describes the translation that a rendered article shows in place of the original.
///
/// Pass it to `NativeReaderRenderConfiguration.render(_:images:codeHighlights:translation:)`. The rendered article
/// keeps it, so copy, VoiceOver and the host read the same translation as the text on screen until the next
/// render is installed.
/// - Copy puts the text on screen on the pasteboard as plain text (`NativeReaderCopyRequest.plainText`).
/// - VoiceOver speaks each run in the language of its unit: `targetLanguage` for a translated unit, else
///   `sourceLanguage`.
public struct NativeReaderTranslation: Sendable, Equatable {
    /// The BCP 47 code of the original language, such as "en", or an empty string when it is unknown.
    public let sourceLanguage: String
    /// The BCP 47 code of the translation language, such as "ko", or an empty string when it is unknown.
    public let targetLanguage: String
    /// The UTF-8 source ranges of the units that show a translation. They are sorted by lower bound and do
    /// not overlap. The initializer sorts and merges the ranges that it receives.
    public let translatedRanges: [Range<Int>]

    public init(sourceLanguage: String = "", targetLanguage: String = "", translatedRanges: [Range<Int>] = []) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        var merged: [Range<Int>] = []
        for range in translatedRanges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        self.translatedRanges = merged
    }

    /// Whether a translated unit overlaps `range`. An empty range asks for the unit that contains its position.
    public func isTranslated(range: Range<Int>) -> Bool {
        // Find the first unit that starts at or after the end of `range`. Only the unit before it can overlap,
        // because the units do not overlap one another.
        let end = max(range.upperBound, range.lowerBound + 1)
        var low = 0
        var high = translatedRanges.count
        while low < high {
            let middle = (low + high) / 2
            if translatedRanges[middle].lowerBound < end { low = middle + 1 } else { high = middle }
        }
        return low > 0 && translatedRanges[low - 1].upperBound > range.lowerBound
    }

    /// The BCP 47 code of the source range: the translation language for a translated unit, else the original
    /// language. It is `nil` when the code is unknown. A host can use it for the languages of the headings.
    public func language(of source: Range<Int>) -> String? {
        let code = isTranslated(range: source) ? targetLanguage : sourceLanguage
        return code.isEmpty ? nil : code
    }

    /// The BCP 47 code of `range` of `text`. The first run with a source decides. It is `nil` when no run has a
    /// source or the code is unknown.
    func language(of text: NSAttributedString, range: NSRange? = nil) -> String? {
        var source: Range<Int>?
        let range = range ?? NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.readerSource, in: range) { value, _, stop in
            guard let value = (value as? NSValue)?.rangeValue else { return }
            source = value.location..<NSMaxRange(value)
            stop.pointee = true
        }
        return source.flatMap(language(of:))
    }

    /// `text` with the speech language of each run that has a source, for VoiceOver.
    /// Only a translated render calls it, so the original render stays unchanged.
    func addingSpeechLanguages(to text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.readerSource, in: NSRange(location: 0, length: text.length)) { value, run, _ in
            guard let source = (value as? NSValue)?.rangeValue,
                  let code = language(of: source.location..<NSMaxRange(source)) else { return }
            result.addAttribute(.readerSpeechLanguage, value: code, range: run)
        }
        return NSAttributedString(attributedString: result)
    }
}

extension NSAttributedString.Key {
    /// The platform attribute that names the spoken language of a run.
    #if os(macOS)
    static let readerSpeechLanguage = NSAttributedString.Key.accessibilityLanguage
    #else
    static let readerSpeechLanguage = NSAttributedString.Key.accessibilitySpeechLanguage
    #endif
}
