// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import SwiftUI

/// Movie, show, season or episode page in the TV app's layout: full-bleed
/// art under a transparent bar, actions, episodes, then related rows.
struct IOSPlexDetailView: View {
    let item: MediaItem
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.plexActions) private var actions
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var detail: MediaItemDetail?
    @State private var seasons: [MediaItem] = []
    @State private var seasonKey: MediaItemRef?
    @State private var episodes: [MediaItem] = []
    @State private var episodesSeasonKey: MediaItemRef?
    /// The picked season's own extras, shown with the show's.
    @State private var seasonExtras: [MediaItemDetail.Extra] = []
    @State private var upcoming: [UpcomingEpisode] = []
    @AppStorage(UpcomingEpisode.key) private var showsUpcoming = true
    @State private var related: [MediaItem] = []
    @State private var error: String?
    @State private var loadedRevision: Int?
    @State private var showingInfo = false
    /// The system's appearance, for the info sheet: the page itself is always dark.
    @Environment(\.colorScheme) private var systemColorScheme
    /// The synopsis at three lines and in full, to tell whether the three lines cut it off.
    @State private var summaryHeight = (shown: CGFloat.zero, full: CGFloat.zero)

    private var shown: MediaItem { detail?.item ?? item }

    /// A season opens its show: only the season picker shows one season. It starts on that season.
    init(item: MediaItem) {
        self.item = item.seasonShow ?? item
        _seasonKey = State(initialValue: item.kind == .season ? item.ref : nil)
    }
    private var isSeries: Bool { shown.kind == .show || shown.kind == .season }
    private var regular: Bool { sizeClass == .regular }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    IOSPlexDetailHeader(
                        item: shown,
                        detail: detail,
                        playTarget: playTarget,
                        isLoading: detail == nil && error == nil,
                        size: CGSize(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top)
                    )
                    if detail == nil, let error {
                        IOSPlexErrorView(title: "Couldn't Load", message: error) { await load() }
                    } else {
                        sections(leading: IOSShelfGeometry.leading)
                    }
                }
                .padding(.bottom, 32)
            }
            .ignoresSafeArea(edges: .top)
            .refreshable { await load() }
        }
        // The page is dark in both modes, like the header art it continues.
        .iosPlexAmbient(shown)
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(shown.showTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .task(id: browse.watchStateRevision) {
            guard loadedRevision != browse.watchStateRevision else { return }
            await load()
        }
        .task(id: seasonKey) { await loadEpisodes() }
        .task(id: seasonKey) { await loadSeasonExtras() }
        // Turning the setting off runs it again, and the load answers with none.
        .task(id: showsUpcoming ? detail?.item.ref : nil) {
            guard let detail, !item.isMetadataOnly else { return }
            upcoming = await UpcomingEpisode.load(for: detail)
        }
    }

    @ViewBuilder
    private func sections(leading: CGFloat) -> some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, leading)
        }
        if let episode = playTarget.flatMap({
            EpisodePicker.episodeDescription(for: $0, overview: nil, on: shown.kind)
        }) {
            summaryView(episode.body, prefix: episode.prefix).padding(.horizontal, leading)
        } else if let summary = shown.overview, !summary.isEmpty {
            summaryView(summary).padding(.horizontal, leading)
        }
        // A title not in the library has no seasons to browse; Request lists them.
        if isSeries, !shown.isMetadataOnly {
            episodesSection(leading: leading)
        }
        IOSPlexExtrasRow(detail: detail?.adding(extras: seasonExtras))
        if !related.isEmpty {
            IOSPlexRail(title: String(localized: "More Like This"), kind: .poster, items: related) {
                IOSPlexPosterCard(item: $0, width: $1)
            }
        }
        IOSPlexCastRow(item: shown, detail: detail)
        IOSPlexInformationSection(item: shown, detail: detail).padding(.horizontal, leading)
    }

    private func summaryView(_ summary: String, prefix: String? = nil) -> some View {
        let text = Text(AttributedString(boldPrefix: prefix.map { $0 + " " } ?? "", summary))
        return VStack(alignment: .leading, spacing: 4) {
            text
                .font(.body)
                .lineLimit(3)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight.shown = $0 }
                // The whole text at the same width, never drawn: taller than the three lines means they cut it.
                .background(alignment: .topLeading) {
                    text
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight.full = $0 }
                }
            // As in the Apple TV app: the whole text, with the title's information, in a sheet. Shown when
            // the lines cut the text off, or for a tagline, which only the sheet shows.
            if !(detail?.tagline ?? "").isEmpty || summaryHeight.full > summaryHeight.shown + 1 {
                Button("More") { showingInfo = true }
                    .font(.subheadline.bold())
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .sheet(isPresented: $showingInfo) {
            IOSDetailInfoSheet(item: shown, detail: detail, playTarget: playTarget, summary: summary, prefix: prefix)
                .environment(\.colorScheme, systemColorScheme)
        }
    }

    // MARK: - Episodes

    private var currentSeason: MediaItem? { seasons.first { $0.ref == seasonKey } }

    /// Highlighted only when there is something left to watch in this season.
    private var nextUpID: MediaItemRef? {
        if let next = detail?.nextEpisode, episodes.contains(where: { $0.id == next.id }) {
            return next.id
        }
        return (episodes.first(where: \.isInProgress) ?? episodes.first(where: { !$0.countsAsWatched }))?.id
    }

    /// Dated episodes that follow the season showing.
    private var seasonUpcoming: [UpcomingEpisode] {
        upcoming.excluding(episodes)
            .following(season: currentSeason?.seasonNumber, of: seasons.compactMap(\.seasonNumber))
    }

    private func episodesSection(leading: CGFloat) -> some View {
        let next = seasonUpcoming
        return VStack(alignment: .leading, spacing: 14) {
            seasonPicker.padding(.horizontal, leading)
            if episodesSeasonKey != seasonKey {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else if regular {
                let entries = episodes.map(IOSPlexEpisodeEntry.episode)
                    + (next.isEmpty ? [] : [.divider] + next.map(IOSPlexEpisodeEntry.upcoming))
                IOSShelfRow(kind: .landscape, items: entries, initialID: nextUpID.map(AnyHashable.init)) {
                    EmptyView()
                } tile: { entry, width in
                    switch entry {
                    case .episode(let episode):
                        IOSPlexEpisodeCell(episode: episode, isNextUp: episode.id == nextUpID, layout: .card(width))
                    case .divider:
                        IOSPlexUpcomingDivider(layout: .card(width))
                    case .upcoming(let episode):
                        IOSPlexUpcomingCell(show: shown, episode: episode, layout: .card(width))
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(episodes) { episode in
                        IOSPlexEpisodeCell(episode: episode, isNextUp: episode.id == nextUpID, layout: .row)
                            .transition(.opacity)
                    }
                    if !next.isEmpty {
                        IOSPlexUpcomingDivider(layout: .row)
                        ForEach(next) { IOSPlexUpcomingCell(show: shown, episode: $0, layout: .row) }
                    }
                }
                .padding(.horizontal, leading)
            }
        }
    }

    /// The season menu: switch seasons, or download the one showing.
    @ViewBuilder
    private var seasonPicker: some View {
        let title = currentSeason?.seasonLabel ?? String(localized: "Episodes")
        if seasons.count > 1 || (currentSeason != nil && canDownload) {
            Menu {
                if seasons.count > 1 {
                    Picker("Season", selection: $seasonKey) {
                        ForEach(seasons) { Text($0.seasonLabel).tag(Optional($0.ref)) }
                    }
                }
                if let season = currentSeason, canDownload {
                    Section {
                        Button("Download Season", systemImage: "arrow.down.circle") { actions.download(season) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title).font(.title3.bold())
                    Image(systemName: "chevron.down").font(.subheadline.bold())
                }
                .foregroundStyle(.primary)
            }
            .accessibilityLabel("Season, \(title)")
        } else {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
        }
    }

    private var canDownload: Bool { browse.canDownload(item) }

    // MARK: - Play target

    /// Movies and episodes play themselves; a show plays On Deck, then the
    /// next episode of the loaded season.
    private var playTarget: MediaItem? {
        if shown.isPlayable { return shown }
        if shown.kind == .show, let next = detail?.nextEpisode { return next }
        guard episodesSeasonKey != nil else { return nil }
        return MediaItem.nextUp(in: episodes)
    }

    // MARK: - Loading

    private func load() async {
        if item.isMetadataOnly { return await loadCatalogTitle() }
        do {
            let provider = try browse.provider(for: item.ref)
            let loaded = try await provider.fullDetail(for: item.ref)
            detail = loaded
            error = nil
            switch loaded.item.kind {
            case .show:
                seasons = try await provider.children(of: loaded.item.ref).filter { $0.kind == .season }.sortedByNumber()
                let keep = seasons.contains { $0.ref == seasonKey }
                await selectSeason(keep ? seasonKey : initialSeasonKey(show: loaded))
            case .season:
                seasons = [loaded.item]
                await selectSeason(loaded.item.ref)
            default:
                break
            }
            loadedRevision = browse.watchStateRevision
            if related.isEmpty, loaded.item.kind == .movie || loaded.item.kind == .show {
                related = (try? await provider.moreLikeThis(for: loaded.item.ref, kind: loaded.item.kind)) ?? []
            }
        } catch let error where isCancellationError(error) {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A title not in the library (a Seerr result, a Discover pick) has no server: its page fills in
    /// as TMDB, Plex Discover and Seerr each answer.
    private func loadCatalogTitle() async {
        for await page in CatalogTitlePage.updates(for: item, from: CatalogTitlePage(detail: detail, related: related)) {
            guard !Task.isCancelled else { return }
            if let found = page.detail { detail = found }
            related = page.related
        }
        guard !Task.isCancelled else { return }
        // The catalog answers every failure with "not found".
        guard detail != nil else {
            error = String(localized: "Try again in a moment.")
            return
        }
        error = nil
        loadedRevision = browse.watchStateRevision
    }

    /// Selecting a new season loads it through `.task(id: seasonKey)`; the
    /// same season reloads here so watch state repaints.
    private func selectSeason(_ key: MediaItemRef?) async {
        if key == seasonKey {
            await loadEpisodes(force: true)
        } else {
            seasonKey = key
        }
    }

    /// The next episode's season, else the first season with unwatched
    /// episodes, else the first real season.
    private func initialSeasonKey(show: MediaItemDetail) -> MediaItemRef? {
        if let key = show.nextEpisode?.parentRef, seasons.contains(where: { $0.ref == key }) {
            return key
        }
        let real = seasons.filter { ($0.seasonNumber ?? 0) > 0 }
        return (real.first { !$0.countsAsWatched } ?? real.first ?? seasons.first)?.ref
    }

    private func loadEpisodes(force: Bool = false) async {
        guard let key = seasonKey, force || episodesSeasonKey != key,
              let season = seasons.first(where: { $0.ref == key }) else { return }
        do {
            let loaded = try await browse.provider(for: season.ref).children(of: season.ref).sortedByNumber()
            guard seasonKey == key else { return }
            // A deleted episode fades out of the list.
            let shrank = episodesSeasonKey == key && loaded.count < episodes.count
            withAnimation(shrank ? .default : nil) { episodes = loaded }
            episodesSeasonKey = key
        } catch let error where isCancellationError(error) {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadSeasonExtras() async {
        seasonExtras = []
        guard shown.kind == .show, let key = seasonKey else { return }
        let loaded = try? await browse.provider(for: key).fullDetail(for: key).extras
        if seasonKey == key { seasonExtras = loaded ?? [] }
    }
}

// MARK: - Header

private struct IOSPlexDetailHeader: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    let playTarget: MediaItem?
    let isLoading: Bool
    /// Screen size including the area under the navigation bar.
    let size: CGSize
    @Environment(\.plexActions) private var actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var browse: BrowseStore
    /// Asked of the server for the page's title; nil until it answers.
    @State private var onList: Bool?
    @State private var onScreen = false
    @State private var inView = true
    /// What Versions plays (a show's Play episode) and the other copies of it.
    @State private var versionSubject: MediaItemDetail?
    @State private var otherCopies: [VersionPicker.Copy] = []
    /// Seerr's state for a title not in the library; nil otherwise or when Seerr is off.
    @State private var request: SeerrRequestModel?
    @State private var findingVersions = false

    private var isWide: Bool { size.width > size.height }

    private var height: CGFloat {
        let natural = isWide ? min(size.width * 9 / 16, size.height * 0.7) : size.height * 0.62
        return max(natural, 360)
    }

    var body: some View {
        ZStack(alignment: isWide ? .bottomLeading : .bottom) {
            // The fade is extended with the art, so the strip under a side bar darkens with it.
            IOSItemArtwork(item: item, kind: .backdrop, width: size.width, aspectRatio: 16 / 9)
                .overlay {
                    IOSThemeVideoBackdrop(item: item.ref, isActive: onScreen && inView, playsThemeMusic: true)
                        .allowsHitTesting(false)
                }
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.25),
                            .init(color: .black.opacity(0.7), location: 0.7),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .backgroundExtensionEffect()
                // The art and its scrim fade out into the page's ambient wash.
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.75),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            titleBlock
                .frame(maxWidth: isWide ? 560 : .infinity, alignment: isWide ? .leading : .center)
                .padding(.horizontal, IOSShelfGeometry.leading)
                .padding(.bottom, 20)
        }
        .frame(height: height)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onScrollVisibilityChange(threshold: 0.3) { inView = $0 }
    }

    private var metadataItems: [String] {
        let date: String? = item.kind == .episode
            ? item.releaseDate.flatMap(IOSPlexInformationSection.formattedDate)
            : item.year.map(String.init)
        let genres = (detail?.genres.nilIfEmpty ?? item.genres)?.prefix(2).joined(separator: ", ")
        return [date, item.runtimeText, genres]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
    }

    /// 4K, DV, Atmos, CC, SDH, AD, in the Apple TV app's order, from the file Play starts (a show's episode).
    private var badges: [String] { versionSubject?.primarySource?.detailBadges ?? [] }

    private var titleBlock: some View {
        VStack(alignment: isWide ? .leading : .center, spacing: 10) {
            IOSPlexResolvedLogo(
                item: item,
                fallbackTitle: item.showTitle,
                maxWidth: isWide ? 360 : 280,
                maxHeight: isWide ? 110 : 90,
                fallbackFont: .largeTitle.bold(),
                alignment: isWide ? .bottomLeading : .bottom,
                textAlignment: isWide ? .leading : .center
            )
            if item.kind == .episode || item.kind == .season {
                Text([item.episodeCode, item.displayTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(isWide ? .leading : .center)
            }
            HStack(spacing: 8) {
                Text(metadataItems.joined(separator: " · "))
                if let rating = detail?.contentRating ?? item.contentRating, !rating.isEmpty {
                    Text(rating).plexPill()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(1)
            if !badges.isEmpty {
                HStack(spacing: 6) {
                    ForEach(badges, id: \.self) { IOSMediaBadge(text: $0) }
                }
            }

            actionRow.padding(.top, 6)

            if let target = playTarget, target.id != item.id, let code = target.episodeCode {
                Text([code, target.title].joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
    }

    /// Play fills the row; watched state lives in More. Accessibility sizes stack the circles below.
    private var actionRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            // Play shows only where `IOSPlaybackGate` allows it.
            if canPlay {
                playButton.layoutPriority(1)
            } else if let request {
                // A title not in the library: Request in Play's place.
                IOSSeerrRequestButton(model: request).layoutPriority(1)
            } else if isCatalogTitle {
                watchlistButton.layoutPriority(1)
            }
            HStack(spacing: 12) {
                if canPlay, item.kind == .show {
                    Button { actions.shuffleShow(item) } label: {
                        if actions.preparingID == IOSPlexActions.shuffleID(providerID: item.ref.providerID,
                                                                           itemID: item.ref.itemID) {
                            ProgressView().frame(width: 22, height: 22)
                        } else {
                            Image(systemName: "shuffle").frame(width: 22, height: 22)
                        }
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Shuffle")
                }
                if browse.supportsWatchlist(item), !(isCatalogTitle && request == nil) {
                    let onList = onList ?? false
                    circleButton(onList ? "checkmark" : "plus", label: onList ? "Remove from Watchlist" : "Add to Watchlist") {
                        actions.setWatchlisted(item, !onList)
                    }
                }
                if FavoritesFeed.canFavorite(item) {
                    let isFavorite = browse.isFavorite(item)
                    circleButton(isFavorite ? "heart.fill" : "heart",
                                 label: isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                        actions.setFavorite(item, !isFavorite)
                    }
                }
                if canPlay, let subject = versionSubject {
                    if subject.versionLoader != nil {
                        findVersionsButton(subject)
                    } else {
                        let options = VersionPicker.options(for: subject, copies: otherCopies)
                        if !options.isEmpty { IOSVersionMenu(options: options, subject: subject.item) }
                    }
                }
                if item.isPlayable, canDownload {
                    IOSDownloadButton(item: item)
                }
                // Its actions (watched, refresh metadata) need the title on a server.
                if !item.isMetadataOnly {
                    Menu {
                        // No Delete: the page would be left showing what it deleted.
                        IOSPlexItemMenu(item: item, showsPlay: false, showsWatchlist: false, showsFavorite: false, showsDelete: false)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("More")
                }
            }
        }
        .frame(maxWidth: 480)
        .controlSize(.large)
        .task(id: item.ref) { await loadWatchlistState() }
        .task(id: [detail?.item.ref, playTarget?.ref]) { await loadVersions() }
        .task(id: item.ref) { await loadSeerr() }
        .onReceive(NotificationCenter.default.publisher(for: SeerrSettings.didChangeNotification)) { _ in
            Task { await loadSeerr() }
        }
        .onReceive(PlexWatchlistService.shared.$watchlistItems.dropFirst()) { _ in
            Task { await loadWatchlistState() }
        }
    }

    private func loadSeerr() async {
        guard let model = SeerrRequestModel(item: item) else { request = nil; return }
        request = model
        await model.load()
    }

    /// Versions' files first, then the other libraries' and servers' copies.
    private func loadVersions() async {
        versionSubject = nil
        otherCopies = []
        guard let detail, let subject = await TitleCopies.subject(of: detail, playTarget: playTarget),
              !Task.isCancelled else { return }
        versionSubject = subject
        let servers = TitleCopies.servers(for: item, libraries: browse.libraries)
        guard !servers.isEmpty else { return }
        let found = await TitleCopies.versions(of: subject, on: servers)
        guard !Task.isCancelled else { return }
        otherCopies = found.copies
    }

    private var canPlay: Bool { IOSPlaybackGate.canPlay(item.ref) }
    private var canDownload: Bool { browse.canDownload(item) }
    /// A TMDB title (Discover) has nothing to play: Watchlist is its main button, as on tvOS.
    private var isCatalogTitle: Bool { item.isMetadataOnly && browse.supportsWatchlist(item) }

    private var watchlistButton: some View {
        let onList = onList ?? false
        let label: LocalizedStringKey = onList ? "Remove from Watchlist" : "Add to Watchlist"
        return Button { actions.setWatchlisted(item, !onList) } label: {
            Label("Watchlist", systemImage: onList ? "checkmark" : "plus")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .accessibilityLabel(label)
    }

    private func loadWatchlistState() async {
        if let state = await browse.watchlistState(item) { onList = state }
    }

    private var playButton: some View {
        Button {
            if let playTarget { actions.play(playTarget) }
        } label: {
            // Drops the bar, then the time left, before it would truncate.
            ViewThatFits(in: .horizontal) {
                playLabel(bar: true, timeLeft: true)
                playLabel(bar: false, timeLeft: true)
                playLabel(bar: false, timeLeft: false)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .disabled(playTarget == nil)
        .opacity(playTarget == nil && isLoading ? 0.6 : 1)
    }

    private func playLabel(bar: Bool, timeLeft: Bool) -> some View {
        HStack(spacing: 8) {
            if actions.preparingID == playTarget?.ref.actionKey, playTarget != nil {
                ProgressView()
            } else {
                Image(systemName: "play.fill")
            }
            Text(playTarget?.isInProgress == true ? "Resume" : "Play")
            if let target = playTarget, target.isInProgress {
                if bar, let fraction = target.progressBarFraction {
                    ProgressView(value: fraction)
                        .frame(width: 36)
                        .accessibilityHidden(true)
                }
                if timeLeft, let left = target.timeLeftText {
                    Text(bar ? left : "\u{00B7} \(left)").font(.subheadline)
                }
            }
        }
    }

    /// Asks a server that holds a title's versions back; the menu takes this button's place.
    private func findVersionsButton(_ subject: MediaItemDetail) -> some View {
        Button {
            findingVersions = true
            Task {
                let loaded = await VersionPicker.loadVersions(of: subject)
                findingVersions = false
                if let loaded, versionSubject?.item.ref == subject.item.ref { versionSubject = loaded }
            }
        } label: {
            Group {
                if findingVersions { ProgressView() } else { Image(systemName: "square.stack.3d.up") }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(findingVersions)
        .accessibilityLabel("Find Versions")
    }

    private func circleButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 22)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

/// One of the hero's technical badges: filled for definition and HDR, outlined for the rest, as Apple
/// draws them. Dolby's are text, not its logos.
struct IOSMediaBadge: View {
    let text: String

    var body: some View {
        let filled = MediaSource.filledBadges.contains(text)
        Text(verbatim: text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            // Primary-based: white on the dark hero, black on a light info sheet.
            .foregroundStyle(filled ? AnyShapeStyle(.background) : AnyShapeStyle(.primary.opacity(0.85)))
            .background {
                if filled {
                    RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.85))
                } else {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.7), lineWidth: 1)
                }
            }
            .accessibilityLabel(Self.spokenName(text))
    }

    /// "DV" read aloud as "Dolby Vision", and so on.
    static func spokenName(_ badge: String) -> String {
        switch badge {
        case "DV": String(localized: "Dolby Vision")
        case "Atmos": String(localized: "Dolby Atmos")
        case "CC": String(localized: "Closed Captions")
        case "SDH": String(localized: "Subtitles for the Deaf and Hard of Hearing")
        case "AD": String(localized: "Audio Description")
        default: badge
        }
    }
}
