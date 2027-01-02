// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EIDSign",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "EIDSignCore", targets: ["EIDSignCore"]),
        .library(name: "EIDSignStamp", targets: ["EIDSignStamp"]),
        .library(name: "EIDSignAppModel", targets: ["EIDSignAppModel"]),
        .executable(name: "eidsign", targets: ["eidsign"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.3.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
    ],
    targets: [
        .target(name: "CPKCS11", path: "Sources/CPKCS11"),
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(
            name: "EIDSignCore",
            dependencies: [
                "CPKCS11", "CZlib",
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
            ]
        ),
        .executableTarget(
            name: "eidsign",
            dependencies: [
                "EIDSignCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "EIDSignCoreTests",
            // `eidsign` gives the tests in-process access to CLI logic (PIN policy, messages, output writing).
            dependencies: ["EIDSignCore", "CPKCS11", "eidsign"],
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "EIDSignStamp",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.copy("Resources/moldsign-emblem.png")]
        ),
        .testTarget(
            name: "EIDSignStampTests",
            dependencies: ["EIDSignStamp", .product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.copy("Fixtures")]
        ),
        .target(name: "EIDSignAppModel", dependencies: ["EIDSignCore", "EIDSignStamp"]),
        .testTarget(name: "EIDSignAppModelTests", dependencies: ["EIDSignAppModel", "EIDSignCore", "EIDSignStamp"]),
    ],
    swiftLanguageModes: [.v6]
)
