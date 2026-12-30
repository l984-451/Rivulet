import Testing
import UIKit
@testable import Rivulet

@MainActor
struct EpisodeCellFocusTests {
    @Test(arguments: [EpisodeCell.Layout.stacked, .sideBySide])
    func thumbnailGuideFollowsCardMode(layout: EpisodeCell.Layout) throws {
        let cell = EpisodeCell(layout: layout)
        let episode = JellyfinFixtures.mediaItem("episode", kind: .episode)
        cell.configure(episode: episode)
        let guide = try #require(cell.layoutGuides.compactMap { $0 as? UIFocusGuide }.first)
        #expect(guide.isEnabled == (layout == .stacked))
        #expect(guide.preferredFocusEnvironments.first === cell.preferredFocusEnvironments.first)

        cell.configure(searchResult: episode)
        #expect(guide.isEnabled == false)
        cell.resetFocusVisual()
        #expect(guide.isEnabled == false)

        cell.configure(episode: episode)
        #expect(guide.isEnabled == (layout == .stacked))
        cell.configure(trailer: BelowFoldTrailer(
            id: "trailer", title: "Trailer", artworkURL: nil, durationFormatted: nil, providerID: "stub"))
        #expect(guide.isEnabled == false)
        cell.resetFocusVisual()
        #expect(guide.isEnabled == false)
    }

    /// The badges cover the card at its own size, and the modal clean-up keeps them there.
    @Test func overlayCoversTheArtworkAfterCleanup() throws {
        let cell = EpisodeCell(layout: .stacked)
        cell.configure(episode: JellyfinFixtures.mediaItem("episode", kind: .episode))
        cell.layoutIfNeeded()
        ShelfRowCell.clearFocusAppearance(in: cell)
        let scaler = try #require(cell.artworkView.subviews.compactMap { $0 as? RestingScaleView }.first)
        let image = try #require(scaler.subviews.compactMap { $0 as? UIImageView }.first)
        let overlay = try #require(image.overlayContentView.subviews.compactMap { $0 as? RestingScaleView }.first)
        #expect(scaler.transform == RoundedPoster.borderScale())
        let frame = overlay.convert(overlay.bounds, to: cell.artworkView)
        let card = cell.artworkView.bounds
        #expect(abs(frame.midX - card.midX) < 0.01 && abs(frame.midY - card.midY) < 0.01)
        #expect(abs(frame.width - card.width) < 0.01 && abs(frame.height - card.height) < 0.01)
        #expect(overlay.bounds.size == card.size)
    }
}
