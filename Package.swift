// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PDFAblage",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PDFAblage", targets: ["PDFAblage"]),
        .executable(name: "PDFAblageChecks", targets: ["PDFAblageChecks"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "PDFAblageCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "PDFAblage", dependencies: ["PDFAblageCore", .product(name: "Sparkle", package: "Sparkle")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "PDFAblageChecks", dependencies: ["PDFAblageCore"], path: "Tests/PDFAblageCoreTests")
    ]
)
