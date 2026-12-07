// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FrolothReader",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "FrolothWebReader", targets: ["FrolothWebReader"]),
        .library(name: "FrolothNativeReader", targets: ["FrolothNativeReader"])
    ],
    dependencies: [
        .package(url: "https://github.com/Froloth/FrolothMarkdown.git", from: "0.2.0"),
        .package(url: "https://github.com/swhitty/SwiftDraw", from: "0.30.0")
    ],
    targets: [
        .target(
            name: "FrolothWebReader",
            dependencies: [
                .product(name: "FrolothMarkdown", package: "FrolothMarkdown")
            ]
        ),
        .target(
            name: "FrolothNativeReader",
            dependencies: [
                .product(name: "FrolothMarkdown", package: "FrolothMarkdown"),
                .product(name: "FrolothMarkdownImage", package: "FrolothMarkdown"),
                .product(name: "FrolothLaTeX", package: "FrolothMarkdown"),
                .product(name: "FrolothMermaid", package: "FrolothMarkdown"),
                .product(name: "FrolothCodeSyntax", package: "FrolothMarkdown"),
                "SwiftDraw"
            ]
        ),
        .testTarget(name: "FrolothWebReaderTests", dependencies: ["FrolothWebReader"]),
        .testTarget(name: "FrolothNativeReaderTests", dependencies: ["FrolothNativeReader"])
    ]
)
