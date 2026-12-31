import XCTest
@testable import Rivulet

final class AudioTrackQualityLabelTests: XCTestCase {
    private func dts(_ profile: String?) -> AudioTrack {
        AudioTrack(id: "1", index: 1, codec: "dca", profile: profile, channels: 8, channelLayout: "7.1",
                   language: "en", title: nil, extendedTitle: nil, bitrate: nil, samplingRate: nil,
                   isDefault: true, isForced: false, isSelected: false)
    }

    func test_dtsX_isNotReadAsMA() {
        XCTAssertEqual(dts("ma + dts:x").qualityLabel, "DTS-X 7.1")
        XCTAssertEqual(dts("dts:x").qualityLabel, "DTS-X 7.1")
    }

    func test_dtsHDMAAndPlainDTS_areUnchanged() {
        XCTAssertEqual(dts("ma").qualityLabel, "DTS-HD MA 7.1")
        XCTAssertEqual(dts("dts").qualityLabel, "DTS 7.1")
    }
}
