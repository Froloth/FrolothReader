// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OozooReader",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "OozooWebReader", targets: ["OozooWebReader"]),
        .library(name: "OozooNativeReader", targets: ["OozooNativeReader"])
    ],
    dependencies: [
        .package(url: "https://github.com/oozoofrog/OozooMarkdown.git", from: "0.1.0"),
        .package(url: "https://github.com/swhitty/SwiftDraw", revision: "7a54105a4e3d3afd5d3da3fa736abc021c728428")
    ],
    targets: [
        .target(
            name: "OozooWebReader",
            dependencies: [
                .product(name: "OozooMarkdown", package: "OozooMarkdown")
            ]
        ),
        .target(
            name: "OozooNativeReader",
            dependencies: [
                .product(name: "OozooMarkdown", package: "OozooMarkdown"),
                .product(name: "OozooMarkdownImage", package: "OozooMarkdown"),
                .product(name: "OozooLaTeX", package: "OozooMarkdown"),
                .product(name: "OozooMermaid", package: "OozooMarkdown"),
                .product(name: "OozooCodeSyntax", package: "OozooMarkdown"),
                "SwiftDraw"
            ]
        ),
        .testTarget(name: "OozooWebReaderTests", dependencies: ["OozooWebReader"]),
        .testTarget(name: "OozooNativeReaderTests", dependencies: ["OozooNativeReader"])
    ]
)
