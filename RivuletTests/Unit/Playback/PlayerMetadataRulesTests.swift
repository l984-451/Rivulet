// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import Rivulet

@MainActor
struct PlayerMetadataRulesTests {
    @Test(arguments: [(false, nil as String?, false), (true, nil, true), (false, "/library/streams/1", true)])
    func subtitleFormatNamesSidecarsWithoutLosingFlags(_ input: (Bool, String?, Bool)) {
        let (external, key, expectsExternalLabel) = input
        let track = MediaTrack(id: 1, name: "English", codec: "srt", isForced: true,
                               isHearingImpaired: true, subtitleKey: key, isExternal: external)
        let codec = "SRT"
        let format = expectsExternalLabel ? String(localized: "\(codec) External") : codec
        let expected = [String(localized: "Forced"), "SDH", format].joined(separator: " • ")
        #expect(track.subtitleMenuSubtitle == expected)
    }
}
