// swift-tools-version: 6.0
// Temporary: lets `mac-build swift test` run the GlitchTip symbolication dump.
import PackageDescription

let package = Package(
    name: "RivuletDiagnostics",
    targets: [
        .testTarget(name: "DiagnosticsTests", path: "Tools/Diagnostics")
    ]
)