import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Share an immutable palette and label provider between rendering and interaction.
public final class NativeReaderResources: Sendable, Equatable {
    public enum Role: Sendable { case text, secondaryText, accent, background, raisedBackground, number, string }
    public let color: @Sendable (Role) -> NativeReaderColor
    public let label: @Sendable (String.LocalizationValue, Locale) -> String

    public init(
        color: @escaping @Sendable (Role) -> NativeReaderColor,
        label: @escaping @Sendable (String.LocalizationValue, Locale) -> String = {
            String(localized: $0, locale: $1)
        }
    ) {
        self.color = color
        self.label = label
    }

    func text(_ key: String.LocalizationValue, locale: Locale = .current) -> String { label(key, locale) }

    public static func == (lhs: NativeReaderResources, rhs: NativeReaderResources) -> Bool { lhs === rhs }

    public static let standard = NativeReaderResources { role in
        #if os(macOS)
        switch role {
        case .text: .labelColor
        case .secondaryText: .secondaryLabelColor
        case .accent: .controlAccentColor
        case .background: .textBackgroundColor
        case .raisedBackground: .controlBackgroundColor
        case .number: .systemPurple
        case .string: .systemGreen
        }
        #else
        switch role {
        case .text: .label
        case .secondaryText: .secondaryLabel
        case .accent: .systemBlue
        case .background: .systemBackground
        case .raisedBackground: .secondarySystemBackground
        case .number: .systemPurple
        case .string: .systemGreen
        }
        #endif
    }
}
