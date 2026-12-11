// swift-tools-version:5.9
import PackageDescription
import Foundation

// The upstream Vault submodule requires separate repository access.
let includeVault = ProcessInfo.processInfo.environment["RAYMARCH_WITHOUT_VAULT"] != "1"

let package = Package(
    name: "Raymarch",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "raymarch", targets: ["Raymarch"]),
    ],
    dependencies: includeVault ? [
        // The password manager, a git submodule: git submodule update --init
        .package(path: "Vault"),
    ] : [],
    targets: [
        // Release builds optimize across the two modules, so the app's calls into the core are inlined
        // and its generics specialized as if they were one.
        .target(name: "RaymarchCore", swiftSettings: [
            .unsafeFlags(["-cross-module-optimization"], .when(configuration: .release)),
        ]),
        .executableTarget(name: "Raymarch", dependencies: ["RaymarchCore"] + (includeVault ? [.product(name: "VaultKit", package: "Vault")] : []), exclude: includeVault ? [] : ["PasswordsExtension.swift"], swiftSettings: [
            .unsafeFlags(["-cross-module-optimization"], .when(configuration: .release)),
        ]),
        .testTarget(name: "RaymarchCoreTests", dependencies: ["RaymarchCore"]),
    ]
)
