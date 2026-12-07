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

    public init(inset: CGFloat, install: (@MainActor (UIScrollView, CGFloat) -> UIView?)? = nil) {
        self.inset = inset
        self.install = install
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
