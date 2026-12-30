// swift-tools-version: 6.0
//
// DeckMini — native controller for the Elgato Stream Deck Mini.
//
// Dependencies: none fetched from the network. HIDAPI (0.15.0 pre-release) is vendored in
// Sources/CHIDAPI under its BSD-style license (see ThirdParty/NOTICES.md).

import PackageDescription

let package = Package(
    name: "DeckMini",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeckCore", targets: ["DeckCore"]),
        .library(name: "DeckHID", targets: ["DeckHID"]),
    ],
    targets: [
        // Vendored HIDAPI (C). One backend is compiled per platform via hidapi_platform.c.
        .target(
            name: "CHIDAPI",
            path: "Sources/CHIDAPI",
            exclude: ["mac", "linux", "LICENSE.txt", "LICENSE-bsd.txt", "VERSION"],
            sources: ["hidapi_platform.c"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-w"]), // vendored code: silence upstream warnings
            ],
            linkerSettings: [
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
                .linkedLibrary("udev", .when(platforms: [.linux])),
            ]
        ),

        // Platform-independent core: models, navigation, config, logging, mic state machine.
        .target(name: "DeckCore"),

        // Stream Deck Mini protocol + HID transports: mock, and IOKit on macOS. HIDAPI is not part of the Mac app.
        .target(
            name: "DeckHID",
            dependencies: ["DeckCore", .target(name: "CHIDAPI", condition: .when(platforms: [.linux]))],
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
