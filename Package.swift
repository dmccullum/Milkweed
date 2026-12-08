// swift-tools-version: 6.2
import PackageDescription

// Xcode's SWIFT_APPROACHABLE_CONCURRENCY features not already on in Swift 6 mode.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances")
]
let mainActorByDefault: [SwiftSetting] = [.defaultIsolation(MainActor.self)] + approachableConcurrency

let package = Package(
    name: "Milkweed",
    platforms: [.macOS(.v26)],
    products: [
        // File model (exact bytes, encoding, line endings) and the Markdown parse. No UI imports.
        .library(name: "MilkweedCore", targets: ["MilkweedCore"]),
        // The Mac app: one Markdown document per window, native tabs.
        .executable(name: "MilkweedApp", targets: ["MilkweedApp"]),
        .executable(name: "MilkweedQuickLookExtension", targets: ["MilkweedQuickLookExtension"])
    ],
    dependencies: [
        .package(url: "https://github.com/dmccullum/DMKit.git", from: "1.1.0"),
        // CommonMark + GFM. MilkweedCore drives swift-markdown's cmark-gfm directly (footnotes and autolinks,
        // which swift-markdown's own parser leaves off); swift-markdown's HTMLFormatter is used by the spec tests.
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0")
    ],
    targets: [
        // Value types, safe off the main actor (loading, tests), so no default isolation here.
        .target(
            name: "MilkweedCore",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            swiftSettings: approachableConcurrency
        ),
        // The AppKit text view on TextKit 2. Never touches `layoutManager` (that drops to TextKit 1).
        .target(name: "MilkweedEditor", dependencies: ["MilkweedCore"], swiftSettings: mainActorByDefault),
        // Print, PDF and snapshots of MilkweedCore's HTML in a locked-down offscreen WKWebView (no network, no page
        // scripts, pictures only from the document's folder).
        .target(name: "MilkweedRender", dependencies: ["MilkweedCore"], swiftSettings: mainActorByDefault),
        // Quick Look preview HTML (Core's renderer, raw HTML escaped), shared by the extension and its tests.
        .target(name: "MilkweedQuickLook", dependencies: ["MilkweedCore"], swiftSettings: approachableConcurrency),
        // The Quick Look extension's executable: no `main`, the entry point is NSExtensionMain. Scripts/build-app.sh
        // wraps it in Contents/PlugIns/MilkweedQuickLook.appex with Resources/QuickLook's Info.plist and sandbox.
        .executableTarget(
            name: "MilkweedQuickLookExtension",
            dependencies: ["MilkweedQuickLook"],
            swiftSettings: approachableConcurrency + [.unsafeFlags(["-application-extension"])],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"]),
                .linkedFramework("QuickLookUI")
            ]
        ),
        .executableTarget(
            name: "MilkweedApp",
            dependencies: ["MilkweedCore", "MilkweedEditor", "MilkweedRender", .product(name: "DMKit", package: "DMKit")],
            swiftSettings: mainActorByDefault
        ),
        .testTarget(
            name: "MilkweedCoreTests",
            dependencies: ["MilkweedCore", .product(name: "Markdown", package: "swift-markdown")],
            swiftSettings: approachableConcurrency
        )
    ],
    swiftLanguageModes: [.v6]
)
