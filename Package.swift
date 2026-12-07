// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MacIDEA",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MacIDEA", targets: ["MacIDEA"]),
        .library(name: "MacIDEAModuleAPI", targets: ["MacIDEAModuleAPI"]),
        .library(name: "MacIDEAApplicationKernel", targets: ["MacIDEAApplicationKernel"]),
        .library(name: "MacIDEACoreContracts", targets: ["MacIDEACoreContracts"]),
        .library(name: "MacIDEALanguageExtensionSupport", targets: ["MacIDEALanguageExtensionSupport"]),
        .library(name: "MacIDEAGitModule", targets: ["MacIDEAGitModule"]),
        .library(name: "MacIDEASearchModule", targets: ["MacIDEASearchModule"]),
        .library(name: "MacIDEALocalHistoryModule", targets: ["MacIDEALocalHistoryModule"]),
        .library(name: "MacIDEATerminalModule", targets: ["MacIDEATerminalModule"]),
        .library(name: "MacIDEADatabaseModule", targets: ["MacIDEADatabaseModule"]),
        .library(name: "MacIDEAAIAgentModule", targets: ["MacIDEAAIAgentModule"]),
        .library(name: "MacIDEAAIAssistanceModule", targets: ["MacIDEAAIAssistanceModule"]),
        .library(name: "MacIDEAExecutionModule", targets: ["MacIDEAExecutionModule"]),
        .library(name: "MacIDEADebugModule", targets: ["MacIDEADebugModule"]),
        .library(name: "MacIDEALanguageIntelligenceModule", targets: ["MacIDEALanguageIntelligenceModule"]),
        .library(name: "MacIDEAWorkspaceModule", targets: ["MacIDEAWorkspaceModule"]),
        .library(name: "MacIDEAGoSupportModule", targets: ["MacIDEAGoSupportModule"]),
        .library(name: "MacIDEARustSupportModule", targets: ["MacIDEARustSupportModule"]),
        .library(name: "MacIDEAPythonSupportModule", targets: ["MacIDEAPythonSupportModule"]),
        .library(name: "MacIDEAHTTPSupportModule", targets: ["MacIDEAHTTPSupportModule"]),
        .library(name: "MacIDEAWebSupportModule", targets: ["MacIDEAWebSupportModule"]),
        .executable(name: "MacIDEACoreVerifier", targets: ["MacIDEACoreVerifier"]),
        .executable(name: "MacIDEAGitGraphVerifier", targets: ["MacIDEAGitGraphVerifier"]),
        .executable(name: "MacIDEAGitPerformanceVerifier", targets: ["MacIDEAGitPerformanceVerifier"]),
        .executable(name: "MacIDEAOfficialPluginVerifier", targets: ["MacIDEAOfficialPluginVerifier"])
    ],
    dependencies: [
        .package(path: "third_party/SwiftTerm"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.9.6"),
        .package(url: "https://github.com/swiftlang/swift-testing.git", exact: "6.2.4")
    ],
    targets: [
        .target(
            name: "MacIDEAModuleAPI",
            path: "macos/Sources/MacIDEAModuleAPI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "MacIDEAApplicationKernel",
            dependencies: ["MacIDEAModuleAPI"],
            path: "macos/Sources/MacIDEAApplicationKernel",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "MacIDEACoreContracts",
            dependencies: ["MacIDEAModuleAPI"],
            path: "macos/Sources/MacIDEACoreContracts",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "MacIDEALanguageExtensionSupport",
            dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"],
            path: "macos/Sources/MacIDEALanguageExtensionSupport",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "MacIDEAGitModule",
            dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"],
            path: "macos/Sources/MacIDEAGitModule",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "MacIDEASearchModule",
            dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"],
            path: "macos/Sources/MacIDEASearchModule",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "MacIDEALocalHistoryModule",
            dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"],
            path: "macos/Sources/MacIDEALocalHistoryModule",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(name: "MacIDEATerminalModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEATerminalModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEADatabaseModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEADatabaseModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAAIAgentModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEAAIAgentModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAAIAssistanceModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEAAIAssistanceModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAExecutionModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"], path: "macos/Sources/MacIDEAExecutionModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEADebugModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEADebugModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEALanguageIntelligenceModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEALanguageIntelligenceModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAWorkspaceModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "macos/Sources/MacIDEAWorkspaceModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAGoSupportModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"], path: "Plugins/mac/Official/GoSupport/Sources/MacIDEAGoSupportModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEARustSupportModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"], path: "Plugins/mac/Official/RustSupport/Sources/MacIDEARustSupportModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAPythonSupportModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"], path: "Plugins/mac/Official/PythonSupport/Sources/MacIDEAPythonSupportModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAHTTPSupportModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts"], path: "Plugins/mac/Official/HTTPSupport/Sources/MacIDEAHTTPSupportModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "MacIDEAWebSupportModule", dependencies: ["MacIDEAModuleAPI", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"], path: "Plugins/mac/Official/WebSupport/Sources/MacIDEAWebSupportModule", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "MacIDEARustCore",
            path: "macos/Sources/MacIDEARustCore",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "MacIDEA",
            dependencies: [
                "MacIDEAModuleAPI",
                "MacIDEAApplicationKernel",
                "MacIDEACoreContracts",
                "MacIDEAGitModule",
                "MacIDEASearchModule",
                "MacIDEALocalHistoryModule",
                "MacIDEATerminalModule",
                "MacIDEADatabaseModule",
                "MacIDEAAIAgentModule",
                "MacIDEAAIAssistanceModule",
                "MacIDEAExecutionModule",
                "MacIDEADebugModule",
                "MacIDEALanguageIntelligenceModule",
                "MacIDEAWorkspaceModule",
                "MacIDEARustCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "macos/Sources/MacIDEA",
            resources: [
                .copy("Resources/MarkdownPreview"),
                .copy("Resources/SyntaxHighlighting"),
                .copy("Resources/TerminalShellIntegration"),
                .copy("Resources/WorkbenchBackgrounds")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                // Swift 6.2 aborts while reconstructing debug types for mutable
                // CGFloat captures in layout helpers. Keep direct SwiftPM builds
                // consistent with the supported build and preview scripts.
                .unsafeFlags(["-Xfrontend", "-disable-round-trip-debug-types"])
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "MacIDEATests",
            dependencies: ["MacIDEA", "MacIDEAModuleAPI", "MacIDEAApplicationKernel", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport", "MacIDEAGitModule", "MacIDEADatabaseModule", "MacIDEAAIAgentModule", "MacIDEAAIAssistanceModule", "MacIDEALanguageIntelligenceModule", "MacIDEAGoSupportModule", "MacIDEARustSupportModule", "MacIDEAPythonSupportModule", "MacIDEAHTTPSupportModule", "MacIDEAWebSupportModule", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEATests",
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MacIDEALanguageExtensionSupportTests",
            dependencies: ["MacIDEALanguageExtensionSupport", "MacIDEACoreContracts", "MacIDEAModuleAPI", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEALanguageExtensionSupportTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAApplicationKernelTests",
            dependencies: ["MacIDEAModuleAPI", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAApplicationKernelTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MacIDEATerminalModuleTests",
            dependencies: ["MacIDEATerminalModule", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEATerminalModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAAIAgentModuleTests",
            dependencies: ["MacIDEAAIAgentModule", "MacIDEAApplicationKernel", "MacIDEACoreContracts", "MacIDEAModuleAPI", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAAIAgentModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAAIAssistanceModuleTests",
            dependencies: ["MacIDEAAIAssistanceModule", "MacIDEAApplicationKernel", "MacIDEACoreContracts", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAAIAssistanceModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEASearchModuleTests",
            dependencies: ["MacIDEASearchModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEASearchModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEALocalHistoryModuleTests",
            dependencies: ["MacIDEALocalHistoryModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEALocalHistoryModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAGitModuleTests",
            dependencies: ["MacIDEAGitModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAGitModuleTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "MacIDEAGitPerformanceSupport",
            dependencies: ["MacIDEAGitModule"],
            path: "macos/Tests/MacIDEAGitPerformanceSupport",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAGitPerformanceTests",
            dependencies: [
                "MacIDEA",
                "MacIDEAGitModule",
                "MacIDEAGitPerformanceSupport",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "macos/Tests/MacIDEAGitPerformanceTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEADatabaseModuleTests",
            dependencies: ["MacIDEADatabaseModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEADatabaseModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEALanguageIntelligenceModuleTests",
            dependencies: ["MacIDEALanguageIntelligenceModule", "MacIDEAApplicationKernel", "MacIDEACoreContracts", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEALanguageIntelligenceModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEADebugModuleTests",
            dependencies: ["MacIDEADebugModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEADebugModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAExecutionModuleTests",
            dependencies: ["MacIDEAExecutionModule", "MacIDEAApplicationKernel", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAExecutionModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAWorkspaceModuleTests",
            dependencies: ["MacIDEAWorkspaceModule", "MacIDEAApplicationKernel", .product(name: "Testing", package: "swift-testing")],
            path: "macos/Tests/MacIDEAWorkspaceModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAGoSupportModuleTests",
            dependencies: [
                "MacIDEAGoSupportModule",
                "MacIDEALanguageExtensionSupport",
                "MacIDEAApplicationKernel",
                "MacIDEALanguageIntelligenceModule",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "Plugins/mac/Official/GoSupport/Tests/MacIDEAGoSupportModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEARustSupportModuleTests",
            dependencies: [
                "MacIDEARustSupportModule",
                "MacIDEALanguageExtensionSupport",
                "MacIDEAApplicationKernel",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "Plugins/mac/Official/RustSupport/Tests/MacIDEARustSupportModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAPythonSupportModuleTests",
            dependencies: [
                "MacIDEAPythonSupportModule",
                "MacIDEAApplicationKernel",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "Plugins/mac/Official/PythonSupport/Tests/MacIDEAPythonSupportModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacIDEAWebSupportModuleTests",
            dependencies: [
                "MacIDEAWebSupportModule",
                "MacIDEAApplicationKernel",
                "MacIDEACoreContracts",
                "MacIDEAModuleAPI",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "Plugins/mac/Official/WebSupport/Tests/MacIDEAWebSupportModuleTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "MacIDEACoreVerifier",
            dependencies: ["MacIDEACoreContracts", "MacIDEAGitModule", "MacIDEASearchModule"],
            path: "macos/Tests/MacIDEACoreVerifier",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "MacIDEAGitGraphVerifier",
            dependencies: ["MacIDEAGitModule"],
            path: "macos/Tests/MacIDEAGitGraphVerifier",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "MacIDEAGitPerformanceVerifier",
            dependencies: ["MacIDEAGitModule", "MacIDEAGitPerformanceSupport"],
            path: "macos/Tests/MacIDEAGitPerformanceVerifier",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "MacIDEAOfficialPluginVerifier",
            dependencies: ["MacIDEAModuleAPI", "MacIDEAApplicationKernel", "MacIDEACoreContracts", "MacIDEALanguageExtensionSupport"],
            path: "macos/Tests/MacIDEAOfficialPluginVerifier",
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
