// swift-tools-version: 6.3
import PackageDescription

let circuiteFoundationDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/CircuiteFoundation.git",
    revision: "c952ac5ebe3c21bf0cbd6d6ac239130efd732b3a"
)

let signoffToolSupportDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/SignoffToolSupport.git",
    revision: "9cca85eb46bdec65d5c054d43a9f00a892490160"
)

let semiconductorLayoutDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/semiconductor-layout.git",
    revision: "fb5b97986e761b97e447d809d583ab94c47cf674"
)

let package = Package(
    name: "LVSEngine",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "LVSGraph", targets: ["LVSGraph"]),
        .library(name: "LVSMatching", targets: ["LVSMatching"]),
        .library(name: "LVSCore", targets: ["LVSCore"]),
        .library(name: "LVSNetlistParsing", targets: ["LVSNetlistParsing"]),
        .library(name: "LVSNative", targets: ["LVSNative"]),
        .library(name: "LVSParsers", targets: ["LVSParsers"]),
        .library(name: "LVSAdapters", targets: ["LVSAdapters"]),
        .library(name: "LVSExtractionAdapters", targets: ["LVSExtractionAdapters"]),
        .library(name: "LVSPersistence", targets: ["LVSPersistence"]),
        .library(name: "LVSRuntime", targets: ["LVSRuntime"]),
        .library(name: "LVSEngine", targets: ["LVSEngine"]),
        .library(name: "LVSCLICore", targets: ["LVSCLICore"]),
        .executable(name: "lvsengine", targets: ["LVSCLI"]),
    ],
    dependencies: [
        circuiteFoundationDependency,
        signoffToolSupportDependency,
        semiconductorLayoutDependency,
    ],
    targets: [
        .target(
            name: "LVSGraph",
            dependencies: [
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
            ]
        ),
        .target(name: "LVSMatching", dependencies: ["LVSGraph"]),
        .target(
            name: "LVSCore",
            dependencies: [
                "LVSGraph",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
            ]
        ),
        .target(name: "LVSNetlistParsing", dependencies: ["LVSCore"]),
        .target(
            name: "LVSNative",
            dependencies: [
                "LVSCore",
                "LVSNetlistParsing",
                "LVSGraph",
                "LVSMatching",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
                .product(name: "LayoutCore", package: "semiconductor-layout"),
                .product(name: "LayoutLVSExtraction", package: "semiconductor-layout"),
                .product(name: "LayoutTech", package: "semiconductor-layout"),
                .product(name: "LayoutIO", package: "semiconductor-layout"),
            ]
        ),
        .target(name: "LVSParsers", dependencies: ["LVSCore"]),
        .target(
            name: "LVSAdapters",
            dependencies: [
                "LVSCore",
                "LVSParsers",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "SignoffToolSupport", package: "SignoffToolSupport"),
            ],
            resources: [.copy("Resources/lvs.tcl")]
        ),
        .target(
            name: "LVSExtractionAdapters",
            dependencies: [
                "LVSCore",
                .product(name: "SignoffToolSupport", package: "SignoffToolSupport"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
            ],
            resources: [.copy("Resources/extract_lvs.tcl")]
        ),
        .target(
            name: "LVSPersistence",
            dependencies: [
                "LVSCore",
                "LVSGraph",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
            ]
        ),
        .target(
            name: "LVSRuntime",
            dependencies: [
                "LVSCore",
                "LVSNetlistParsing",
                "LVSNative",
                "LVSAdapters",
                "LVSExtractionAdapters",
                "LVSPersistence",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
                .product(name: "LayoutAutoGen", package: "semiconductor-layout"),
                .product(name: "LayoutCore", package: "semiconductor-layout"),
                .product(name: "LayoutLVSExtraction", package: "semiconductor-layout"),
                .product(name: "LayoutTech", package: "semiconductor-layout"),
                .product(name: "LayoutIO", package: "semiconductor-layout"),
            ]
        ),
        .target(
            name: "LVSEngine",
            dependencies: ["LVSCore", "LVSNetlistParsing", "LVSNative", "LVSParsers", "LVSAdapters", "LVSExtractionAdapters", "LVSPersistence", "LVSRuntime"]
        ),
        .target(
            name: "LVSCLICore",
            dependencies: [
                "LVSEngine",
                .product(name: "SignoffToolSupport", package: "SignoffToolSupport"),
            ]
        ),
        .executableTarget(name: "LVSCLI", dependencies: ["LVSCLICore"], path: "Sources/LVSCLI"),
        .testTarget(name: "LVSAdaptersTests", dependencies: ["LVSAdapters", "LVSCore"]),
        .testTarget(name: "LVSMatchingTests", dependencies: ["LVSGraph", "LVSMatching"]),
        .testTarget(name: "LVSExtractionAdaptersTests", dependencies: ["LVSExtractionAdapters", "LVSCore"]),
        .testTarget(
            name: "LVSNativeTests",
            dependencies: [
                "LVSNative",
                "LVSCore",
                "LVSNetlistParsing",
                .product(name: "LayoutCore", package: "semiconductor-layout"),
                .product(name: "LayoutTech", package: "semiconductor-layout"),
                .product(name: "LayoutIO", package: "semiconductor-layout"),
                .product(name: "LayoutAutoGen", package: "semiconductor-layout"),
            ]
        ),
        .testTarget(name: "LVSParsersTests", dependencies: ["LVSParsers", "LVSCore"]),
        .testTarget(
            name: "LVSRuntimeTests",
            dependencies: [
                "LVSRuntime",
                "LVSPersistence",
                "LVSCore",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
            ]
        ),
        .testTarget(
            name: "LVSCLICoreTests",
            dependencies: [
                "LVSCLICore",
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "LayoutTech", package: "semiconductor-layout"),
            ],
            resources: [.copy("Fixtures")]
        ),
    ]
)
