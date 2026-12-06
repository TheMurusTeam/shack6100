// swift-tools-version: 6.0
//
// X6100Kit — the non-UI core shared by the Mac app and the future iPad app:
// transports (LAN now, USB serial later), the CI-V codec, scope frames and
// the radio state model. ShackCore — the apps' shared models on top of it
// (settings, channels, DX cluster, SSTV storage and macros). Neither may
// ever import AppKit or UIKit.

import PackageDescription

let package = Package(
    name: "X6100Kit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "X6100Kit", targets: ["X6100Kit"]),
        .library(name: "ShackCore", targets: ["ShackCore"]),
        .library(name: "WDSPDenoiser", targets: ["WDSPDenoiser"]),
        .library(name: "RNNoiseDenoiser", targets: ["RNNoiseDenoiser"]),
        .executable(name: "x6100-cli", targets: ["x6100-cli"]),
    ],
    targets: [
        // WDSP's neural noise reduction (C, GPLv2+). Always optimized: at -O0
        // the network would take most of a core.
        .target(
            name: "WDSPNNR",
            exclude: ["README.md"],
            cSettings: [
                .define("NNET_NSLOTS", to: "1"),
                .unsafeFlags(["-O3", "-w"]),
            ]
        ),
        // ft8_lib (MIT): FT8, FT4 and FT2. Optimized like WDSPNNR.
        .target(
            name: "FT8Lib",
            exclude: ["README.md", "LICENSE"],
            cSettings: [
                .headerSearchPath("."),
                .unsafeFlags(["-O3", "-w"]),
            ]
        ),
        // The 1KO125 firmware's DSC receiver (LGPL 2.1+).
        .target(
            name: "DSCLib",
            exclude: ["README.md"],
            cSettings: [
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        // The 1KO125 firmware's WEFAX decoder (LGPL 2.1+), diagnostics off.
        .target(
            name: "WEFAXLib",
            exclude: ["README.md"],
            cSettings: [
                .define("WEFAX_STOP_DIAG", to: "0"),
                .define("WEFAX_PHASE_DIAG", to: "0"),
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        // The 1KO125 firmware's WEFAX post-processing network (LGPL 2.1+):
        // Post Proc. of a saved fax. Optimized: it is heavy.
        .target(
            name: "WEFAXPPLib",
            exclude: ["README.md"],
            cSettings: [
                .unsafeFlags(["-O3", "-w"]),
            ]
        ),
        // The 1KO125 firmware's SSTV receiver (LGPL 2.1+).
        .target(
            name: "SSTVLib",
            exclude: ["README.md"],
            cSettings: [
                .headerSearchPath("."),
                .define("X6100KIT_RGB_INPUT"),
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        // The 1KO125 firmware's SSTV callsign reading (LGPL 2.1+), a derived
        // copy (README): two small networks and the callsign rules.
        // Optimized: the networks are heavy.
        .target(
            name: "SSTVOCRLib",
            exclude: ["README.md"],
            cSettings: [
                .unsafeFlags(["-O3", "-w"]),
            ],
            linkerSettings: [.linkedLibrary("pthread", .when(platforms: [.linux]))]
        ),
        // The 1KO125 firmware's NAVTEX / SITOR-B receiver (LGPL 2.1+).
        .target(
            name: "NAVTEXLib",
            exclude: ["README.md"],
            cSettings: [
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        // The 1KO125 firmware's CW decoder (LGPL 2.1+), C++17, with a small
        // stand-in for the liquid-dsp functions it uses.
        .target(
            name: "CWLib",
            exclude: ["README.md"],
            cxxSettings: [
                .headerSearchPath("."),
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        .target(
            name: "X6100Kit",
            dependencies: ["FT8Lib", "DSCLib", "WEFAXLib", "WEFAXPPLib", "SSTVLib", "SSTVOCRLib", "NAVTEXLib",
                           "CWLib"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        // WDSP's neural noise reduction as a NoiseReducer (GPL, like WDSPNNR):
        // the Mac app's. The iPad app does not link it.
        .target(
            name: "WDSPDenoiser",
            dependencies: ["X6100Kit", "WDSPNNR"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        // RNNoise (Xiph.Org, BSD): the iPad's noise reduction. Weights read at
        // run time from rnnoise_weights.bin (USE_WEIGHTS_FILE).
        .target(
            name: "RNNoiseLib",
            exclude: ["README.md", "COPYING"],
            cSettings: [
                .headerSearchPath("."),
                .define("USE_WEIGHTS_FILE"),
                .define("DISABLE_DEBUG_FLOAT"),
                .unsafeFlags(["-O3", "-w"]),
            ]
        ),
        .target(
            name: "RNNoiseDenoiser",
            dependencies: ["X6100Kit", "RNNoiseLib"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        // The models the Mac and iPad apps share. Resources (default channels,
        // EiBi schedule, SSTV pictures) stay in the app bundle (Bundle.main).
        .target(
            name: "ShackCore",
            dependencies: ["X6100Kit"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .executableTarget(
            name: "x6100-cli",
            dependencies: ["X6100Kit", "WDSPDenoiser"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "X6100KitTests",
            dependencies: ["X6100Kit", "WDSPDenoiser"],
            resources: [.copy("Resources/dsc_call.wav"), .copy("Resources/sstv_robot36.wav"),
                        .copy("Resources/navtex_ma42.wav"), .copy("Resources/sstv_ocr_test.rgb")]
        ),
        .testTarget(
            name: "ShackCoreTests",
            dependencies: ["ShackCore"]
        ),
    ],
    // Swift 5 language mode with complete concurrency checking: the checks
    // are reported as warnings, so a difference between the Linux and Darwin
    // SDK annotations can never break the Xcode build.
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
