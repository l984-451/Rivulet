// Temporary diagnostic for GlitchTip issue 271: symbolicate the crash chain
// (Designed-for-iPad on Mac) against this Mac's dyld shared cache. System
// frameworks are cache-only on macOS 26+, so otool/atos cannot read them;
// dladdr can, from inside a running process. Each image is anchored on a
// known symbol so its load address comes from dladdr itself.
import XCTest
import Darwin
import SwiftUI

private struct DLInfo {
    var dli_fname: UnsafePointer<CChar>?
    var dli_fbase: UnsafeMutableRawPointer?
    var dli_sname: UnsafePointer<CChar>?
    var dli_saddr: UnsafeMutableRawPointer?
}

@_silgen_name("dladdr")
private func myDladdr(_ addr: UnsafeRawPointer?, _ info: UnsafeMutablePointer<DLInfo>) -> Int32

private func fbase(of ptr: UnsafeMutableRawPointer?) -> UInt? {
    guard let ptr else { return nil }
    var info = DLInfo()
    guard myDladdr(ptr, &info) != 0, let fb = info.dli_fbase else { return nil }
    return UInt(bitPattern: fb)
}

final class GlitchTipSymsTests: XCTestCase {
    private func symbol(_ address: UInt) -> String {
        var info = DLInfo()
        let rc = myDladdr(UnsafeRawPointer(bitPattern: address), &info)
        let name = info.dli_sname.flatMap { String(cString: $0) } ?? "?"
        let delta = info.dli_saddr.map { Int(address) - Int(UInt(bitPattern: $0)) } ?? 0
        return "rc=\(rc) \(name) +\(delta)"
    }

    func testDump() {
        // Sanity: the anchor itself.
        let nsam = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "NSApplicationMain")
        guard let appKitBase = fbase(of: nsam) else {
            XCTFail("no AppKit")
            return
        }
        print("GLITCHTIP-SYMS AppKit base=0x\(String(appKitBase, radix: 16))")

        // SwiftUI anchor: type metadata for a SwiftUI type lives in the image.
        let textMeta = unsafeBitCast(Text.init("x") as Any.Type, to: UInt.self)
        print("GLITCHTIP-SYMS Text metadata=0x\(String(textMeta, radix: 16)) \(symbol(textMeta))")
        let swiftUIBase = fbase(of: UnsafeMutableRawPointer(bitPattern: textMeta))

        let chains: [(String, UInt?, [UInt])] = [
            // 27.0 chain (issues 258/260/262/270/271), crash build 26A434
            ("AppKit", appKitBase, [0x24f420, 0x4c4c, 0x2c9f4, 0x30a1f4, 0x3d9dd8]),
            // 27.2 chain (issues 240/252): approximate on a 27.0 Mac
            ("AppKit", appKitBase, [0x24f014, 0x4cec, 0x2ca08, 0x3086c8, 0x3d5e7c]),
        ]
        for (label, base, offsets) in chains {
            guard let base else { print("GLITCHTIP-SYMS \(label): no base"); continue }
            for off in offsets {
                print("GLITCHTIP-SYMS \(label) 0x\(String(off, radix: 16)) -> \(symbol(base + UInt(off)))")
            }
        }
        if let swiftUIBase {
            for off in [UInt(0x7d69e4), 0xb427c8, 0xb4297c, 0x847424, 0xb803fc, 0xb805b0] {
                print("GLITCHTIP-SYMS SwiftUI 0x\(String(off, radix: 16)) -> \(symbol(swiftUIBase + off))")
            }
        }
    }
}