#!/bin/sh
# Temporary diagnostic for GlitchTip issue 271: symbolicate the crash frames
# (Designed-for-iPad on Mac) against this Mac's system binaries.
AK=/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit
UK=/System/iOSSupport/System/Library/Frameworks/UIKit.framework/UIKit
SF=/System/iOSSupport/System/Library/Frameworks/SwiftUI.framework/SwiftUI
UH=/System/iOSSupport/System/Library/PrivateFrameworks/UIKitMacHelper.framework/UIKitMacHelper
sym() {
    b=$1
    shift
    v=$(otool -l "$b" | awk '/segname __TEXT/{f=1} f&&/vmaddr/{print $2; exit}')
    addrs=""
    for o in "$@"; do
        addrs="$addrs $(printf '0x%x' $((v + o)))"
    done
    echo "$b:"
    xcrun atos -o "$b" -arch arm64 $addrs
}
{
echo "GLITCHTIP-SYMS sw_vers=$(sw_vers -productVersion) build=$(sw_vers -buildVersion)"
echo "GLITCHTIP-SYMS pwd=$(pwd) uname=$(uname -a)"
ls -ld /System /System/Library/Frameworks/AppKit.framework /System/iOSSupport /usr/lib/dyld 2>&1
ls /System/Library/Frameworks/AppKit.framework/Versions 2>&1
ls -la /System/Library/Frameworks/AppKit.framework/ 2>&1
ls -la /System/Library/Frameworks/AppKit.framework/Versions/ 2>&1
ls /System/Library/Frameworks/AppKit.framework/Versions/C/ 2>&1 | head -8
ls /System/iOSSupport/System/Library/ 2>&1
ls /System/iOSSupport/System/Library/Frameworks/ 2>&1 | head -8
ls /System/iOSSupport/System/Library/PrivateFrameworks/ 2>&1 | grep -i -E "uikit|UIKit" 
echo "== 27.0 chain (issues 258/260/262/270/271) =="
sym $AK 0x24f420 0x4c4c 0x2c9f4 0x30a1f4 0x3d9dd8
echo "== 27.2 chain (issues 240/252/115?) =="
sym $AK 0x24f014 0x4cec 0x2ca08 0x3086c8 0x3d5e7c
sym $UH 0x44c4
sym $UK 0x43cc
sym $SF 0x7d69e4 0xb427c8 0xb4297c
sym $SF 0x847424 0xb803fc 0xb805b0
sym /usr/lib/dyld 0x31e80
} 2>&1 | awk '{print $0 " failed"}'
