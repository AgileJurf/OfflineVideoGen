// swift-tools-version: 5.10
import PackageDescription
import Foundation

// Xcode maps the optimized CloudInference configuration to SwiftPM release,
// which does not inherit the project's ENABLE_TESTABILITY setting. Only the
// dedicated test-only Cloud workflow needs access to internal regression APIs.
// Ordinary builds and signed Release archives keep their original settings.
let cloudInferenceTestSettings: [SwiftSetting] =
    ProcessInfo.processInfo.environment["CI_WORKFLOW"] == "LOCAL FRAMES — Real Model 9s AV"
        ? [.unsafeFlags(["-enable-testing"])] : []

let package = Package(
    name: "VideoEngine",
    platforms: [.iOS("18.0"), .macOS("15.0")],
    products: [.library(name: "VideoEngine", targets: ["VideoEngine"])],
    targets: [
        .target(name: "VideoEngine", resources: [.process("Resources")],
                swiftSettings: cloudInferenceTestSettings)
    ]
)
