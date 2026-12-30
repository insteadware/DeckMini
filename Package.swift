// swift-tools-version: 6.0
//
// DeckMini — native controller for the Elgato Stream Deck Mini.
//
// Dependencies: none. DeckMini is its own code and Apple's system frameworks.

import PackageDescription

let package = Package(
    name: "DeckMini",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeckCore", targets: ["DeckCore"]),
        .library(name: "DeckHID", targets: ["DeckHID"]),
    ],
    targets: [
        // Platform-independent core: models, navigation, config, logging, mic state machine.
        .target(name: "DeckCore"),

        // Stream Deck Mini protocol + HID transports: mock, and IOKit on macOS.
        .target(
            name: "DeckHID",
            dependencies: ["DeckCore"],
            linkerSettings: [.linkedFramework("IOKit", .when(platforms: [.macOS]))]
        ),

        .testTarget(name: "DeckCoreTests", dependencies: ["DeckCore"]),
        .testTarget(name: "DeckHIDTests", dependencies: ["DeckHID", "DeckCore"]),
    ],
    swiftLanguageModes: [.v6]
)

#if os(macOS)
// macOS app (SwiftUI + AppKit). Built as a plain executable; scripts/build-app.sh bundles it.
// Not declared on Linux, where the GTK4 frontend (DeckLinux) will be added instead.
package.products.append(.executable(name: "DeckMini", targets: ["DeckMac"]))
package.targets.append(
    .executableTarget(
        name: "DeckMac",
        dependencies: ["DeckCore", "DeckHID"],
        linkerSettings: [
            .linkedFramework("CoreAudio"),
            .linkedFramework("AppKit"),
        ]
    )
)
#endif
