import CoreText
import Foundation
import FrolothLaTeX

/// OpenType MATH values are expressed in units of the font's em.
/// Core Text fonts and the copied OpenType table are immutable.
struct NativeReaderMathFont: @unchecked Sendable {
    enum Metric: Int {
        case axisHeight = 1
        case subscriptShift = 4, subscriptTopMax, subscriptDropMin, superscriptShift, crampedSuperscriptShift
        case superscriptBottomMin, superscriptDropMax, scriptGap, spaceAfterScript = 13
        case upperLimitGap, upperLimitRise, lowerLimitGap, lowerLimitDrop
        case stackRise, displayStackRise, stackDrop, displayStackDrop, stackGap, displayStackGap
        case numeratorShift = 28, displayNumeratorShift, denominatorShift, displayDenominatorShift
        case numeratorGap, displayNumeratorGap, fractionRule, denominatorGap, displayDenominatorGap
        case radicalGap = 45, displayRadicalGap, radicalRule, radicalAfterDegree = 50
    }

    static let system: Self? = {
        let name = "STIXTwoMath-Regular"
        let font = CTFontCreateWithName(name as CFString, 1, nil)
        guard CTFontCopyPostScriptName(font) as String == name,
              let table = CTFontCopyTable(font, 0x4D41_5448, []) as Data? else { return nil }
        return Self(base: font, table: table)
    }()

    private let base: CTFont
    private let table: Data

    private func word(_ offset: Int) -> Int {
        guard offset >= 0, offset + 1 < table.count else { return 0 }
        return Int(table[table.startIndex + offset]) << 8 | Int(table[table.startIndex + offset + 1])
    }

    private var units: CGFloat { CGFloat(CTFontGetUnitsPerEm(base)) }
    private var constants: Int { word(4) }

    var displayOperatorHeight: CGFloat { CGFloat(word(constants + 6)) / units }
    var degreeRaise: CGFloat { CGFloat(word(constants + 8 + 51 * 4)) / 100 }

    subscript(_ metric: Metric) -> CGFloat {
        let value = Int16(bitPattern: UInt16(word(constants + 8 + 4 * metric.rawValue)))
        return CGFloat(value) / units
    }

    func scale(level: Int) -> CGFloat {
        level == 0 ? 1 : CGFloat(word(constants + (level - 1) * 2)) / 100
    }

    func font(size: CGFloat) -> CTFont { CTFontCreateCopyWithAttributes(base, size, nil, nil) }

    func verticalGlyph(_ text: String, reaching height: CGFloat) -> CGGlyph? {
        let characters = Array(text.utf16)
        guard characters.count == 1 else { return nil }
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(base, characters, &glyph, 1) else { return nil }
        let variants = word(8)
        let coverage = variants + word(variants + 2)
        guard height > 0, variants != 0, coverage > variants,
              let index = coverageIndex(glyph, at: coverage), index < word(variants + 6) else { return glyph }
        let construction = variants + word(variants + 10 + index * 2)
        for index in 0..<word(construction + 2) {
            let offset = construction + 4 + index * 4
            glyph = CGGlyph(word(offset))
            if CGFloat(word(offset + 2)) / units >= height { break }
        }
        return glyph
    }

    private func coverageIndex(_ glyph: CGGlyph, at offset: Int) -> Int? {
        let count = word(offset + 2)
        switch word(offset) {
        case 1:
            return (0..<count).first { word(offset + 4 + $0 * 2) == Int(glyph) }
        case 2:
            for index in 0..<count {
                let record = offset + 4 + index * 6
                let start = word(record)
                if start <= glyph, glyph <= word(record + 2) { return word(record + 4) + Int(glyph) - start }
            }
            return nil
        default:
            return nil
        }
    }
}

extension MathNode.Font {
    private static let blackboardExceptions: [Unicode.Scalar: Unicode.Scalar] = [
        "C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"
    ]
    private static let calligraphicExceptions: [Unicode.Scalar: Unicode.Scalar] = [
        "B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ",
        "M": "ℳ", "R": "ℛ", "e": "ℯ", "g": "ℊ", "o": "ℴ"
    ]
    private static let greekVariants: [Unicode.Scalar: UInt32] = [
        "∇": 25, "∂": 51, "ϵ": 52, "ϑ": 53, "ϰ": 54, "ϕ": 55, "ϱ": 56, "ϖ": 57
    ]

    func mathGlyphs(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map(glyph)))
    }

    private func glyph(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch self {
        case .upright: return scalar
        case .italic:
            if scalar == "h" { return "ℎ" }
            return alphabet(scalar, upper: 0x1D434, lower: 0x1D44E, greek: 0x1D6E2)
        case .bold:
            return alphabet(scalar, upper: 0x1D400, lower: 0x1D41A, digits: 0x1D7CE, greek: 0x1D6A8)
        case .boldItalic:
            return alphabet(scalar, upper: 0x1D468, lower: 0x1D482, greek: 0x1D71C)
        case .blackboard:
            return Self.blackboardExceptions[scalar]
                ?? alphabet(scalar, upper: 0x1D538, lower: 0x1D552, digits: 0x1D7D8)
        case .calligraphic:
            return Self.calligraphicExceptions[scalar] ?? alphabet(scalar, upper: 0x1D49C, lower: 0x1D4B6)
        }
    }

    private func alphabet(
        _ scalar: Unicode.Scalar, upper: UInt32, lower: UInt32, digits: UInt32? = nil, greek: UInt32? = nil
    ) -> Unicode.Scalar {
        let value = scalar.value
        let mapped: UInt32
        switch value {
        case 0x41...0x5A: mapped = upper + value - 0x41
        case 0x61...0x7A: mapped = lower + value - 0x61
        case 0x30...0x39: mapped = digits.map { $0 + value - 0x30 } ?? value
        case 0x391...0x3A9: mapped = greek.map { $0 + value - 0x391 } ?? value
        case 0x3B1...0x3C9: mapped = greek.map { $0 + 26 + value - 0x3B1 } ?? value
        default:
            mapped = greek.flatMap { start in Self.greekVariants[scalar].map { start + $0 } } ?? value
        }
        return Unicode.Scalar(mapped) ?? scalar
    }
}
