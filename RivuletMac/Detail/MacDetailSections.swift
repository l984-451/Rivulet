// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// One episode as a card in the season's rail. Click plays; the menu has Details.
struct MacEpisodeCell: View {
    let episode: MediaItem
    let isNextUp: Bool
    let width: CGFloat
    @Environment(\.macActions) private var actions

    private var title: String {
        episode.episodeNumber.map { "\($0). \(episode.displayTitle)" } ?? episode.displayTitle
    }

    private var detail: String? { episode.timeLeftText ?? episode.runtimeText }
    private var canPlay: Bool { IOSPlaybackGate.canPlay(episode.ref) }

    var body: some View {
        // A server the gate refuses opens the episode's page instead.
        Button { canPlay ? actions.play(episode) : actions.open(episode) } label: {
            VStack(alignment: .leading, spacing: 8) {
                MacItemArtwork(item: episode, kind: .thumb, width: width, aspectRatio: 16 / 9)
                    .frame(width: width, height: width * 9 / 16)
                    .macWatchState(episode)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        if actions.preparingID == episode.ref.actionKey { ProgressView().controlSize(.small) }
                    }
                    .macTileHover()
                VStack(alignment: .leading, spacing: 2) {
                    if isNextUp { Text("Up Next").font(MacDetailType.caption.bold()).foregroundStyle(.tint) }
                    Text(verbatim: title).font(MacDetailType.label).lineLimit(2)
                    if let detail { Text(verbatim: detail).font(MacDetailType.caption).foregroundStyle(.secondary) }
                }
                if let summary = episode.overview, !summary.isEmpty {
                    Text(verbatim: summary).font(MacDetailType.small).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macContextMenu(episode, showsDetails: true)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel([isNextUp ? String(localized: "Up Next") : nil, title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(episode.watchStateDescription)
    }
}

/// Where the episodes that have not aired begin in the rail.
struct MacUpcomingDivider: View {
    let height: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            line
            Image(systemName: "calendar").font(.headline)
            line
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Coming Up")
    }

    private var line: some View { Rectangle().fill(.secondary.opacity(0.4)).frame(width: 1) }
}

/// An episode that has not aired, with its date on the picture. Clicking it shows the full description.
struct MacUpcomingCell: View {
    let show: MediaItem
    let episode: UpcomingEpisode
    let width: CGFloat
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    @State private var showsDetails = false

    /// The episode's still, or the show's own art while TMDB has none.
    private var imageURL: URL? {
        let art = show.artwork
        return browse.imageURL(episode.stillURL ?? art.backdrop ?? art.thumbnail ?? art.poster,
                               providerID: episode.stillURL == nil ? show.ref.providerID : TMDBMediaMapper.providerID,
                               width: Int(width * displayScale), height: Int(width * displayScale * 9 / 16))
    }

    var body: some View {
        Button { showsDetails = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                MacImage(url: imageURL)
                    .frame(width: width, height: width * 9 / 16)
                    .overlay(alignment: .bottomLeading) {
                        Label(episode.airDay(), systemImage: "calendar")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .macTileHover()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: episode.cardLabel).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                if let overview = episode.overview {
                    Text(verbatim: overview).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .popover(isPresented: $showsDetails) { details }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: episode.title).font(.headline)
            Text(verbatim: episode.airLabel).font(.subheadline).foregroundStyle(.secondary)
            Text(verbatim: episode.overview ?? String(localized: "No description yet."))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(width: 340, alignment: .leading)
        .padding(16)
    }
}

/// Cast & Crew: actors, then directors.
struct MacDetailCast: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.macOpen) private var open

    private struct Person: Identifiable {
        let id: Int
        let name: String
        let role: String?
        let image: URL?
        let source: MediaPerson
    }

    private var people: [Person] {
        guard let detail else { return [] }
        let cast = detail.cast.prefix(30).map { (name: $0.name, role: $0.role, image: $0.imageURL, source: $0) }
        let directors = detail.directors.map { (name: $0.name, role: Optional(String(localized: "Director")), image: $0.imageURL, source: $0) }
        return (cast + directors).filter { !$0.name.isEmpty }.enumerated().map {
            Person(id: $0.offset, name: $0.element.name, role: $0.element.role, image: $0.element.image, source: $0.element.source)
        }
    }

    var body: some View {
        let people = self.people
        if !people.isEmpty {
            let size: CGFloat = 120
            let pixels = Int((size * displayScale).rounded(.up))
            VStack(alignment: .leading, spacing: 10) {
                Text("Cast & Crew").font(MacDetailType.section).padding(.horizontal, MacMetrics.pageMargin)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: MacMetrics.tileGap) {
                        ForEach(people) { person in
                            Button { open(.person(person.source, providerID: item.ref.providerID)) } label: {
                            VStack(spacing: 6) {
                                MacImage(url: browse.imageURL(person.image, providerID: item.ref.providerID, width: pixels, height: pixels))
                                    .overlay {
                                        if person.image == nil {
                                            Image(systemName: "person.fill").font(.title).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(width: size, height: size)
                                    .clipShape(Circle())
                                Text(verbatim: person.name).font(MacDetailType.label).lineLimit(1)
                                if let role = person.role {
                                    Text(verbatim: role).font(MacDetailType.body).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(width: size + 30)
                            .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .contentMargins(.horizontal, MacMetrics.pageMargin, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Trailers and extras from the full detail; clicking one plays it (`IOSPlaybackGate`).
struct MacDetailExtras: View {
    let detail: MediaItemDetail?
    @Environment(\.macActions) private var actions
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL

    private static let youTubePrefix = "youtube:"
    private let width: CGFloat = 240

    private var extras: [MediaItemDetail.Extra] {
        var rows = (detail?.orderedExtras ?? []).filter {
            IOSPlaybackGate.canPlay(MediaItemRef(providerID: $0.providerID, itemID: $0.id))
                && ($0.providerID.hasPrefix("plex:") ? Int($0.id) != nil : true)
        }
        // A title with no trailer of its own gets its YouTube one (Jellyfin, Emby), on the title's artwork.
        if let detail, let id = detail.youTubeTrailerID {
            let art = detail.item.artwork
            rows.insert(MediaItemDetail.Extra(
                id: Self.youTubePrefix + id, title: ExtraSubtype.trailer.displayName,
                thumbnailURL: art.thumbnail ?? art.backdrop ?? art.poster, duration: nil, playbackKey: nil,
                providerID: detail.item.ref.providerID, subtype: .trailer), at: 0)
        }
        return rows
    }

    private func tapped(_ extra: MediaItemDetail.Extra) {
        if extra.id.hasPrefix(Self.youTubePrefix) {
            if let url = YouTubeTrailer.webURL(videoID: String(extra.id.dropFirst(Self.youTubePrefix.count))) { openURL(url) }
        } else {
            actions.playExtra(extra)
        }
    }

    private func runtime(_ extra: MediaItemDetail.Extra) -> String? {
        if extra.id.hasPrefix(Self.youTubePrefix) { return "YouTube" }
        guard let duration = extra.duration, duration > 0 else { return nil }
        let minutes = Int(duration / 60)
        return minutes >= 60 ? String(localized: "\(minutes / 60)h \(minutes % 60)m") : String(localized: "\(minutes)m")
    }

    var body: some View {
        let extras = self.extras
        if !extras.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Extras").font(MacDetailType.section).padding(.horizontal, MacMetrics.pageMargin)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: MacMetrics.tileGap) {
                        ForEach(extras) { extra in
                            Button { tapped(extra) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    MacImage(url: browse.imageURL(extra.thumbnailURL, providerID: extra.providerID,
                                                                  width: Int(width * displayScale), height: Int(width * displayScale * 9 / 16)))
                                        .frame(width: width, height: width * 9 / 16)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay {
                                            if actions.preparingID == extra.id { ProgressView().controlSize(.small) }
                                        }
                                        .macTileHover()
                                    Text(verbatim: extra.title).font(MacDetailType.label).lineLimit(1)
                                    if let runtime = runtime(extra) {
                                        Text(verbatim: runtime).font(MacDetailType.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: width, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .contentMargins(.horizontal, MacMetrics.pageMargin, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Studio, genres, rating, release date, languages: whatever the item has.
struct MacDetailInformation: View {
    let item: MediaItem
    let detail: MediaItemDetail?

    /// A release date as the server wrote it ("2020-01-31", or with a time after it), long form.
    nonisolated static func formattedDate(_ isoDay: String) -> String? {
        guard let date = try? Date(String(isoDay.prefix(10)), strategy: .iso8601.year().month().day().dateSeparator(.dash)) else { return nil }
        return date.formatted(date: .long, time: .omitted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if let ratings = detail?.ratings, !ratings.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Ratings").font(MacDetailType.section).accessibilityAddTraits(.isHeader)
                    HStack(alignment: .top, spacing: 28) {
                        ForEach(ratings, id: \.source) { rating in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: rating.badgeText + (rating.scale ?? "")).font(.title2.weight(.semibold))
                                Text(verbatim: rating.name).font(MacDetailType.body).foregroundStyle(.secondary)
                            }
                            .help(rating.detailText)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            if let reviews = detail?.reviews, !reviews.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Critic Reviews").font(MacDetailType.section).accessibilityAddTraits(.isHeader)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(reviews, id: \.self) { MacReviewCard(review: $0) }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            // The info sheet's sections (MacTitleInfo), side by side as on the Apple TV app's page.
            if let detail {
                let sections = MacTitleInfo.sections(item: item, detail: detail, source: detail.primarySource)
                if !sections.isEmpty {
                    HStack(alignment: .top, spacing: 40) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 14) {
                                Text(verbatim: section.title)
                                    .font(MacDetailType.section)
                                    .accessibilityAddTraits(.isHeader)
                                MacTitleInfoRows(section: section)
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
            }
        }
    }
}

/// One critic excerpt in the inline reviews row (server text, shown verbatim).
private struct MacReviewCard: View {
    let review: CriticReview

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let verdict = review.verdict {
                    Image(systemName: verdict.symbol)
                        .foregroundStyle(verdict == .fresh ? Color.green : Color.red)
                        .accessibilityLabel(verdict.label)
                }
                if let byline = review.byline {
                    Text(verbatim: byline).font(MacDetailType.label).lineLimit(1)
                }
            }
            Text(verbatim: review.excerpt).font(MacDetailType.body).foregroundStyle(.secondary).lineLimit(4)
        }
        .frame(width: 280, alignment: .topLeading)
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The detail page's type below the hero, measured off the Apple TV app (macOS 26): 20 pt bold
/// headings, 13 pt names, labels and text. macOS has no text style at 20 (title2 is 17, title 22).
enum MacDetailType {
    static let section = Font.system(size: 20, weight: .bold)
    static let label = Font.system(size: 13, weight: .medium)
    static let body = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let caption = Font.system(size: 11)
}
