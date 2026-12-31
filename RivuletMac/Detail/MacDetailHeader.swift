// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Combine
import SwiftUI

/// The hero's synopsis. An episode's own description leads with its code.
struct MacDetailSummary: Equatable {
    var prefix: String?
    var body: String
    var tagline: String?
}

/// Backdrop with the title block over it, laid out as the Apple TV app's: logo, kind and genres, a two-line
/// synopsis, year and runtime, then the action row; the director sits at the trailing edge.
struct MacDetailHeader: View {
    let item: MediaItem
    let detail: MediaItemDetail?
    let playTarget: MediaItem?
    let summary: MacDetailSummary?
    let width: CGFloat
    /// The system's appearance, for the info sheet: the page around this is always dark.
    let sheetColorScheme: ColorScheme

    @Environment(\.macActions) private var actions
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: MacPlaybackController
    @ObservedObject private var watchlist = PlexWatchlistService.shared
    /// Asked of the server for the page's title; nil until it answers.
    @State private var onList: Bool?
    @State private var onScreen = false
    @State private var inView = true
    @State private var showingSummary = false
    /// The synopsis at two lines and in full, to tell whether the two lines cut it off.
    @State private var synopsisHeight = (shown: CGFloat.zero, full: CGFloat.zero)
    /// What Versions plays (a show's Play episode) and the other copies of it.
    @State private var versionSubject: MediaItemDetail?
    @State private var otherCopies: [VersionPicker.Copy] = []
    /// Seerr's state for a title not in the library; nil otherwise or when Seerr is off.
    @State private var request: SeerrRequestModel?
    @State private var findingVersions = false

    /// Measured off the Apple TV app (macOS 26): its hero text is 14 pt and the credit 13 pt. macOS has no
    /// 14 pt text style (body is 13, title3 15).
    static let textFont = Font.system(size: 14)
    static let creditFont = Font.system(size: 13)

    /// The art at its own 16:9, as the Apple TV app shows it, up to a height that leaves the page in view.
    static func height(width: CGFloat) -> CGFloat { min(max(width * 9 / 16, 420), 820) }
    private var height: CGFloat { Self.height(width: width) }
    private var canPlay: Bool { IOSPlaybackGate.canPlay(item.ref) }
    private var versionOptions: [VersionPicker.Option] {
        versionSubject.map { VersionPicker.options(for: $0, copies: otherCopies) } ?? []
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            MacItemArtwork(item: item, kind: .backdrop, width: width, aspectRatio: 16 / 9)
                .frame(height: height)
                .clipped()
                .overlay {
                    MacThemeVideoBackdrop(item: item.ref, isActive: onScreen && inView, isCovered: playback.isPresented,
                                          playsThemeMusic: true)
                        .allowsHitTesting(false)
                }
                // A scrim under the text only, as in the Apple TV app: the art stays clear above it and
                // ends in a hard edge.
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.75), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.56), .clear], startPoint: .leading, endPoint: UnitPoint(x: 0.55, y: 0.5))
                }
                // Mirrored and blurred under the glass sidebar, as in the Apple TV app. The art only:
                // the title block is laid over it after, so it never runs under the sidebar.
                .backgroundExtensionEffect()
            VStack(alignment: .leading, spacing: 16) {
                titleBlock.frame(maxWidth: 560, alignment: .leading)
                // The credit gives way to the buttons, then their labels do, so none is cut short.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom) {
                        buttons(actionRow)
                        Spacer(minLength: 24)
                        credit
                    }
                    buttons(actionRow)
                    buttons(actionRow.labelStyle(.iconOnly))
                }
            }
            .padding(.horizontal, MacMetrics.pageMargin)
            .padding(.bottom, 32)
        }
        // No clip here: it would cut off the art's copies under the sidebar.
        .frame(height: height)
        // Not on the MORE button: a sheet takes on its presenter's white text.
        .sheet(isPresented: $showingSummary) {
            MacDetailInfoSheet(item: item, detail: detail, source: versionSubject?.primarySource,
                               summary: summary, meta: dateAndRuntime, badges: badges)
                .environment(\.colorScheme, sheetColorScheme)
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onScrollVisibilityChange(threshold: 0.3) { inView = $0 }
        .task(id: item.ref) { await loadWatchlistState() }
        .task(id: [detail?.item.ref, playTarget?.ref]) { await loadVersions() }
        .task(id: item.ref) { await loadSeerr() }
        .onReceive(NotificationCenter.default.publisher(for: SeerrSettings.didChangeNotification)) { _ in
            Task { await loadSeerr() }
        }
        .onReceive(watchlist.$watchlistItems.dropFirst()) { _ in Task { await loadWatchlistState() } }
    }

    private func loadSeerr() async {
        guard let model = SeerrRequestModel(item: item) else { request = nil; return }
        request = model
        await model.load()
    }

    private var kindLabel: String? {
        switch item.kind {
        case .movie: String(localized: "Movie")
        case .show: String(localized: "TV Show")
        case .season: String(localized: "Season")
        case .episode: String(localized: "Episode")
        case .collection: String(localized: "Collection")
        default: nil
        }
    }

    /// "Movie · Documentary, Drama"
    private var kindAndGenres: String {
        let genres = (detail?.genres.nilIfEmpty ?? item.genres)?.prefix(2).joined(separator: ", ")
        return [kindLabel, genres].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 4K, DV, Atmos, CC, SDH, AD, in the Apple TV app's order, from the file Play starts (a show's episode).
    private var badges: [String] { versionSubject?.primarySource?.detailBadges ?? [] }

    /// "2026 · 1h 37m"
    private var dateAndRuntime: String {
        let date: String? = item.kind == .episode
            ? item.releaseDate.flatMap(MacDetailInformation.formattedDate)
            : item.year.map(String.init)
        return [date, item.runtimeText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacResolvedLogo(item: item, fallbackTitle: item.showTitle, maxWidth: 400, maxHeight: 120,
                            fallbackFont: .largeTitle.bold(), alignment: .bottomLeading, textAlignment: .leading)
                .padding(.bottom, 4)
            if item.kind == .episode || item.kind == .season {
                Text([item.episodeCode, item.displayTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(Self.textFont.bold())
                    .foregroundStyle(.white)
            }
            HStack(spacing: 8) {
                Text(verbatim: kindAndGenres)
                if let rating = detail?.contentRating ?? item.contentRating, !rating.isEmpty {
                    Text(verbatim: rating).macPill()
                }
            }
            .font(Self.textFont.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .lineLimit(1)
            if let tagline = summary?.tagline, !tagline.isEmpty {
                Text(verbatim: tagline)
                    .font(Self.textFont.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
            }
            if let summary, !summary.body.isEmpty { synopsis(summary) }
            if !dateAndRuntime.isEmpty || !badges.isEmpty {
                HStack(spacing: 6) {
                    if !dateAndRuntime.isEmpty { Text(verbatim: dateAndRuntime).padding(.trailing, 2) }
                    ForEach(badges, id: \.self) { MacMediaBadge(text: $0) }
                }
                .font(Self.textFont)
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
            }
        }
    }

    /// The buttons at their own width, over the episode Play starts unless the synopsis names it.
    private func buttons(_ row: some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row.fixedSize()
            if summary?.prefix == nil, let target = playTarget, target.id != item.id, let code = target.episodeCode {
                Text([code, target.title].joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
    }

    /// Two lines, with MORE when they cut the text off.
    private func synopsis(_ summary: MacDetailSummary) -> some View {
        let text = Text(AttributedString(boldPrefix: summary.prefix.map { "\($0) " } ?? "", summary.body))
        return HStack(alignment: .lastTextBaseline, spacing: 6) {
            text
                .lineLimit(2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { synopsisHeight.shown = $0 }
                // The whole text at the same width, never drawn: taller than the two lines means they cut it.
                // Showing MORE only narrows the text, so this cannot flip back and forth.
                .background(alignment: .topLeading) {
                    text
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { synopsisHeight.full = $0 }
                }
            if synopsisHeight.full > synopsisHeight.shown + 1 {
                Button("MORE") { showingSummary = true }
                    .buttonStyle(.plain)
                    .font(Self.textFont.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .font(Self.textFont)
        .foregroundStyle(.white.opacity(0.85))
    }

    /// "Starring …" over "Director …", at the trailing edge of the hero as in the Apple TV app.
    @ViewBuilder
    private var credit: some View {
        let cast = (detail?.cast ?? []).prefix(3).map(\.name)
        let directors = (detail?.directors ?? []).prefix(2).map(\.name)
        if !cast.isEmpty || !directors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !cast.isEmpty { creditLine(String(localized: "Starring"), cast) }
                if !directors.isEmpty {
                    creditLine(directors.count > 1 ? String(localized: "Directors") : String(localized: "Director"), directors)
                }
            }
            .font(Self.creditFont)
            // Sized to its text, up to 360, so it ends on the trailing margin instead of
            // leaving the rest of a fixed-width box empty to its right.
            .frame(maxWidth: 360, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// One line, so a long cast wraps under its label instead of being cut off.
    private func creditLine(_ label: String, _ names: [String]) -> some View {
        Text("\(Text(verbatim: label).foregroundStyle(.white.opacity(0.6))) \(Text(verbatim: names.joined(separator: ", ")).foregroundStyle(.white.opacity(0.9)))")
            .lineLimit(2)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            // A title not in the library: Request in Play's place.
            if let request { MacSeerrRequestButton(model: request) }
            if canPlay {
                playButton
                if let target = playTarget, target.isInProgress {
                    Button { actions.playFromBeginning(target) } label: {
                        Label("From Beginning", systemImage: "arrow.counterclockwise")
                    }
                }
                if let subject = versionSubject, subject.versionLoader != nil {
                    findVersionsButton(subject)
                } else if let subject = versionSubject, !versionOptions.isEmpty {
                    MacVersionMenu(options: versionOptions, subject: subject.item)
                }
                if item.kind == .show {
                    Button { actions.shuffleShow(item) } label: {
                        if actions.preparingID == MacActions.shuffleID(providerID: item.ref.providerID, itemID: item.ref.itemID) {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "shuffle")
                        }
                    }
                    .buttonBorderShape(.circle)
                    .help("Shuffle")
                    .accessibilityLabel("Shuffle")
                }
            }
            // A TMDB title (Discover) has nothing to play: Watchlist is its main button, as on tvOS,
            // unless Seerr is showing Request in Play's place.
            if item.isMetadataOnly, request == nil, browse.supportsWatchlist(item) {
                watchlistButton
            } else if browse.supportsWatchlist(item) {
                let onList = onList ?? false
                iconButton(onList ? "checkmark" : "plus", help: onList ? "Remove from Watchlist" : "Add to Watchlist") {
                    actions.setWatchlisted(item, !onList)
                }
            }
            if FavoritesFeed.canFavorite(item) {
                let isFavorite = browse.isFavorite(item)
                iconButton(isFavorite ? "heart.fill" : "heart", help: isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                    actions.setFavorite(item, !isFavorite)
                }
            }
            if item.isPlayable, browse.canDownload(item) {
                MacDownloadButton(item: item).buttonBorderShape(.circle)
            }
            // Its actions (watched, refresh metadata) need the title on a server.
            if !item.isMetadataOnly {
                Menu {
                    // No Delete: the page would be left showing what it deleted.
                    MacItemMenu(item: item, showsPlay: false, showsWatchlist: false, showsFavorite: false, showsDelete: false)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuIndicator(.hidden)
                .buttonBorderShape(.circle)
                .fixedSize()
                .help("More")
                .accessibilityLabel("More")
            }
        }
        // Glass beside the white Play capsule, as in the Apple TV app.
        .buttonStyle(.glass)
        .controlSize(.large)
    }

    private var watchlistButton: some View {
        let onList = onList ?? false
        let help: LocalizedStringKey = onList ? "Remove from Watchlist" : "Add to Watchlist"
        return Button { actions.setWatchlisted(item, !onList) } label: {
            Label("Watchlist", systemImage: onList ? "checkmark" : "plus")
        }
        .buttonStyle(MacPrimaryButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func iconButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonBorderShape(.circle)
            .help(help)
            .accessibilityLabel(help)
    }

    private var playButton: some View {
        Button { if let playTarget { actions.play(playTarget) } } label: {
            HStack(spacing: 8) {
                if actions.preparingID == playTarget?.ref.actionKey, playTarget != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                }
                Text(playTarget?.isInProgress == true ? "Resume" : "Play")
                if let target = playTarget, target.isInProgress {
                    if let fraction = target.progressBarFraction {
                        MacProgressBar(fraction: fraction, color: .black).frame(width: 36)
                    }
                    if let left = target.timeLeftText { Text(left).font(.callout) }
                }
            }
            .lineLimit(1)
        }
        .buttonStyle(MacPrimaryButtonStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(playTarget == nil)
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
            if findingVersions {
                ProgressView().controlSize(.small)
            } else {
                Label("Find Versions", systemImage: "square.stack.3d.up")
            }
        }
        .disabled(findingVersions)
        .help("Find Versions")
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

    private func loadWatchlistState() async {
        if let state = await browse.watchlistState(item) { onList = state }
    }
}

/// The Apple TV app's main button: a white capsule with black text, wider than its label.
struct MacPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 22)
            .frame(minWidth: 130, minHeight: 34)
            .background(.white.opacity(configuration.isPressed ? 0.8 : 1), in: .capsule)
            .opacity(isEnabled ? 1 : 0.6)
            .contentShape(.capsule)
    }
}

/// One of the hero's technical badges: filled for definition and HDR, outlined for the rest, as Apple
/// draws them. Dolby's are text, not its logos.
struct MacMediaBadge: View {
    let text: String

    var body: some View {
        let filled = MediaSource.filledBadges.contains(text)
        Text(verbatim: text)
            .font(.system(size: 11, weight: .bold))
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
