// swift-tools-version:5.9
import PackageDescription
import Foundation

// The upstream Vault submodule requires separate repository access.
let environment = ProcessInfo.processInfo.environment
let includeVault = (environment["SPOTTER_WITHOUT_VAULT"] ?? environment["RAYMARCH_WITHOUT_VAULT"]) != "1"

let package = Package(
    name: "Spotter",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "spotter", targets: ["Raymarch"]),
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
