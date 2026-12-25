// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PDFCore",
    defaultLocalization: "en",
    platforms: [.macOS("26.0")],
    products: [.library(name: "PDFCore", targets: ["PDFCore"])],
    targets: [
        .target(name: "PDFCore", resources: [.process("Resources")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PDFCoreTests", dependencies: ["PDFCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
