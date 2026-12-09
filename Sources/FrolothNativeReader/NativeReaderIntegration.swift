import SwiftUI
import FrolothMarkdown

@MainActor
public protocol NativeReaderDisplay: AnyObject {
    func beginReaderInterval(_ phase: StaticString) -> (() -> Void)?
    func trackNative(in view: NativeReaderPlatformView, ready: @escaping () -> Bool)
}

public struct NativeReaderHeader {
    let inset: CGFloat
    #if os(iOS)
    let install: (@MainActor (UIScrollView, CGFloat) -> UIView?)?
    let replacingText: (@MainActor (Bool, UIScrollView) -> Void)?

    /// - Parameters:
    ///   - install: Shows the header in the scroll view of the reader at the given top and returns its view.
    ///   - replacingText: Receives `true` before the reader replaces the text of the same article, such as for a
    ///     translation revision, and `false` after the text and its scroll position are settled. A header can
    ///     pause effects that follow the scroll offset, such as a fade under the navigation bar, so that the
    ///     transient offsets of the replacement do not make it flicker.
    public init(
        inset: CGFloat, install: (@MainActor (UIScrollView, CGFloat) -> UIView?)? = nil,
        replacingText: (@MainActor (Bool, UIScrollView) -> Void)? = nil
    ) {
        self.inset = inset
        self.install = install
        self.replacingText = replacingText
    }
    #else
    public init(inset: CGFloat) { self.inset = inset }
    #endif
}

@MainActor
public protocol NativeReaderPositionDelegate: AnyObject {
    func setHeadings(_ headings: [ReadingHeading])
    func setCurrentHeading(_ id: Int?)
    func setHeadingJump(_ jump: @escaping (Int) -> Void)
    func updateScroll(_ distance: CGFloat)
    func updateProgress(_ fraction: Double?)
}

@MainActor
public protocol NativeReaderPositionStore {
    func load() async -> Double
    func save(_ position: Double)
    func flush()
}
