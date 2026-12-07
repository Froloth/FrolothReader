import Foundation

public struct WebReaderTheme: Sendable {
    public struct Colors: Sendable {
        let variables: String

        /// Each value is a 24-bit sRGB color in 0xRRGGBB order.
        public init(paper: UInt32, ink: UInt32, muted: UInt32, accent: UInt32, raised: UInt32) {
            func rgb(_ value: UInt32) -> String { String(format: "#%06x", value & 0xffffff) }
            variables = "--paper: \(rgb(paper)); --ink: \(rgb(ink)); --muted: \(rgb(muted)); "
                + "--accent: \(rgb(accent)); --raised: \(rgb(raised));"
        }
    }

    let fontSize: Double
    let colorsCSS: String

    public init(
        fontSize: Double,
        light: Colors = .init(paper: 0xffffff, ink: 0x202020, muted: 0x606060, accent: 0x245a92, raised: 0xf2f2f2),
        dark: Colors = .init(paper: 0x202020, ink: 0xf5f5f5, muted: 0xbcbcbc, accent: 0x99c4ee, raised: 0x303030)
    ) {
        self.fontSize = fontSize
        colorsCSS = ":root { color-scheme: light dark; \(light.variables) }\n"
            + "@media (prefers-color-scheme: dark) { :root { \(dark.variables) } }"
    }
}

public struct WebReaderLabels: Sendable {
    let missingImage: String
    let selectTable: String
    let copy: String
    let copySource: String
    let copyImage: String

    public init(missingImage: String = "Image unavailable", selectTable: String = "Select Table", copy: String = "Copy",
                copySource: String = "Copy Source", copyImage: String = "Copy Image") {
        self.missingImage = missingImage
        self.selectTable = selectTable
        self.copy = copy
        self.copySource = copySource
        self.copyImage = copyImage
    }
}
