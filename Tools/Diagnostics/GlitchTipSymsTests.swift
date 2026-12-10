// Temporary diagnostic for GlitchTip issue 271: symbolicate the crash chain
// (Designed-for-iPad on Mac) against this Mac's dyld shared cache. System
// frameworks are cache-only on macOS 26+, so otool/atos cannot read them;
// dladdr can, from inside a running process.
import XCTest
import Darwin

@_silgen_name("_dyld_image_count")
private func dgImageCount() -> UInt32

@_silgen_name("_dyld_get_image_name")
private func dgImageName(_ index: UInt32) -> UnsafePointer<CChar>?

@_silgen_name("_dyld_get_image_header")
private func dgImageHeader(_ index: Int32) -> UnsafeRawPointer?

@_silgen_name("_dyld_get_image_vmaddr_slide")
private func dgImageSlide(_ index: Int32) -> Int

private struct DLInfo {
    var dli_fname: UnsafePointer<CChar>?
    var dli_fbase: UnsafeMutableRawPointer?
    var dli_sname: UnsafePointer<CChar>?
    var dli_saddr: UnsafeMutableRawPointer?
}

@_silgen_name("dladdr")
private func myDladdr(_ addr: UnsafeRawPointer?, _ info: UnsafeMutablePointer<DLInfo>) -> Int32

final class GlitchTipSymsTests: XCTestCase {
    private func imageBases(endingWith suffix: String) -> [UInt] {
        var bases: [UInt] = []
        let count = dgImageCount()
        for i in 0..<count {
            guard let name = dgImageName(i).map({ String(cString: $0) }),
                  name.hasSuffix(suffix),
                  let header = dgImageHeader(Int32(i)) else { continue }
            let hdr = header.assumingMemoryBound(to: mach_header_64.self).pointee
            var cmdPtr = header.advanced(by: MemoryLayout<mach_header_64>.size)
            for _ in 0..<Int(hdr.ncmds) {
                let cmd = cmdPtr.assumingMemoryBound(to: load_command.self).pointee
                if cmd.cmd == LC_SEGMENT_64 {
                    let seg = cmdPtr.advanced(by: MemoryLayout<load_command>.size)
                        .assumingMemoryBound(to: segment_command_64.self).pointee
                    if seg.vmaddr != 0 { // skip __PAGEZERO; __TEXT is the one we want
                        let slide = dgImageSlide(Int32(i))
                        print("GLITCHTIP-SYMS image \(name) slide=\(slide) vmaddr=\(String(seg.vmaddr, radix: 16))")
                        bases.append(UInt(seg.vmaddr) + UInt(bitPattern: slide))
                        break
                    }
                }
                cmdPtr = cmdPtr.advanced(by: Int(cmd.cmdsize))
            }
        }
        return bases
    }

    private func symbol(_ address: UInt) -> String {
        var info = DLInfo()
        let rc = myDladdr(UnsafeRawPointer(bitPattern: address), &info)
        let fname = info.dli_fname.flatMap { String(cString: $0) } ?? "?"
        let name = info.dli_sname.flatMap { String(cString: $0) } ?? "?"
        let delta = Int(address) - Int(UInt(bitPattern: info.dli_saddr))
        return "rc=\(rc) fname=\(fname) \(name) +\(delta)"
    }

    func testDump() {
        let load = [
            "/System/iOSSupport/System/Library/Frameworks/UIKit.framework/UIKit",
            "/System/iOSSupport/System/Library/Frameworks/SwiftUI.framework/SwiftUI",
            "/System/iOSSupport/System/Library/PrivateFrameworks/UIKitMacHelper.framework/UIKitMacHelper",
        ]
        for path in load where dlopen(path, RTLD_NOW) == nil {
            print("GLITCHTIP-SYMS dlopen failed: \(path)")
        }

        let chains: [(String, [UInt])] = [
            // 27.0 chain (issues 258/260/262/270/271), crash build 26A434
            ("AppKit", [0x24f420, 0x4c4c, 0x2c9f4, 0x30a1f4, 0x3d9dd8]),
            // 27.2 chain (issues 240/252): approximate on a 27.0 Mac
            ("AppKit", [0x24f014, 0x4cec, 0x2ca08, 0x3086c8, 0x3d5e7c]),
            ("UIKitMacHelper", [0x44c4]),
            ("UIKitCore", [0x43cc]),
            ("UIKit", [0x43cc]),
            ("SwiftUI", [0x7d69e4, 0xb427c8, 0xb4297c, 0x847424, 0xb803fc, 0xb805b0]),
            ("dyld", [0x31e80]),
        ]
        let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "NSApplicationMain")
        print("GLITCHTIP-SYMS NSApplicationMain at \(String(describing: sym))")
        if let sym {
            var info = DLInfo()
            _ = myDladdr(UnsafeRawPointer(sym), &info)
            print("GLITCHTIP-SYMS fbase=\(String(describing: info.dli_fbase))")
        }

        for (suffix, offsets) in chains {
            let bases = imageBases(endingWith: "/" + suffix)
            if bases.isEmpty {
                print("GLITCHTIP-SYMS \(suffix): no loaded image")
                continue
            }
            for base in bases {
                for off in offsets {
                    print("GLITCHTIP-SYMS \(suffix) 0x\(String(off, radix: 16)) -> \(symbol(base + UInt(off)))")
                }
            }
        }
    }
}