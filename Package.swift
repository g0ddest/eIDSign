// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MDSign",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MDSignCore", targets: ["MDSignCore"]),
        .library(name: "MDSignStamp", targets: ["MDSignStamp"]),
        .library(name: "MDSignAppModel", targets: ["MDSignAppModel"]),
        .executable(name: "eidsign", targets: ["eidsign"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.3.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "CPKCS11", path: "Sources/CPKCS11"),
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(
            name: "MDSignCore",
            dependencies: [
                "CPKCS11", "CZlib",
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
            ]
        ),
        .executableTarget(
            name: "eidsign",
            dependencies: [
                "MDSignCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "MDSignCoreTests",
            // `eidsign` gives the tests in-process access to CLI logic (PIN policy, messages, output writing).
            dependencies: ["MDSignCore", "CPKCS11", "eidsign"],
            resources: [.copy("Fixtures")]
        ),
        .target(name: "MDSignStamp", resources: [.copy("Resources/moldsign-emblem.png")]),
        .testTarget(name: "MDSignStampTests", dependencies: ["MDSignStamp"]),
        .target(name: "MDSignAppModel", dependencies: ["MDSignCore", "MDSignStamp"]),
        .testTarget(name: "MDSignAppModelTests", dependencies: ["MDSignAppModel", "MDSignCore", "MDSignStamp"]),
    ],
    swiftLanguageModes: [.v6]
)
