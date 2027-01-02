// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Combine
import SwiftUI

/// The Search tab: the system search field, result tabs, recent searches and grouped results, and the
/// loaded Live TV guide's programs.
struct IOSPlexSearchView: View {
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: IOSPlaybackController
    @AppStorage("iosRecentSearches") private var recentsRaw = ""
    @State private var query = ""
    @State private var scope = SearchTab.topResults
    @State private var results = SearchHits()
    @State private var liveResults: [LiveSearchResult] = []
    @State private var liveChannels: [UnifiedChannel] = []
    /// The query the Live TV results answer; Show All holds until another one.
    @State private var liveQuery = ""
    @State private var showsAllChannels = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var liveSearcher = LiveProgramSearcher()
    @ObservedObject private var liveStore = LiveTVDataStore.shared
    @ObservedObject private var musicLibraries = MusicLibraries.shared
    @StateObject private var recorder = LiveRecorder()
    @State private var liveSelection: LiveProgrammeSelection?
    @State private var pendingPlay: UnifiedChannel?
    @State private var searchRevision = 0
    private struct SearchKey: Equatable {
        let query: String
        let revision: Int
    }
    @State private var showExpiry = false
    /// Seerr's results: titles to request, minus what is already available.
    @State private var requestable: [SeerrTitle] = []
    /// Titles that fit a query describing one (`DescriptionSearch`).
    @State private var guesses: [MediaItem] = []
    @State private var isGuessing = false
    @State private var isSearching = false
    @State private var error: String?

    var body: some View {
        content
            .navigationTitle("Search")
            .searchable(text: $query, prompt: browse.hasServers
                        ? String(localized: "Movies, Shows, Music, and More")
                        : String(localized: "Search Live TV"))
            .safeAreaBar(edge: .top) {
                if !trimmedQuery.isEmpty, !scopes.isEmpty { tabBar }
            }
            .onSubmit(of: .search) { remember(trimmedQuery) }
            .toolbar {
                IOSAccountToolbarItem()
            }
            .task(id: SearchKey(query: query, revision: searchRevision)) { IOSExtrasStage.search(query); await search() }
            .alert("Sign In to Seerr Again", isPresented: $showExpiry) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(SeerrError.sessionExpired.localizedDescription)
            }
            .onReceive(NotificationCenter.default.publisher(for: SeerrCatalog.didRequestNotification)) { note in
                guard let update = note.object as? SeerrCatalog.RequestUpdate,
                      let idx = requestable.firstIndex(where: { $0.kind == update.kind && $0.tmdbID == update.tmdbID }) else { return }
                requestable[idx].availability = update.availability
            }
            .onReceive(NotificationCenter.default.publisher(for: SeerrSettings.didChangeNotification)) { _ in
                requestable = []
                searchRevision += 1
            }
            .onReceive(PlexUserProfileManager.shared.$selectedUser.dropFirst()) { _ in
                requestable = []
                searchRevision += 1
            }
            // Opening a result pushes over this view; that is when the query counts as a recent search.
            .onDisappear {
                if hasResults { remember(trimmedQuery) }
                Task { await DescriptionSearch.shared.pause() }
            }
            // The guide filling in redraws the Live TV results of a query already typed.
            .task(id: liveStore.programSearchToken) { await refreshLiveResults() }
            .sheet(item: $liveSelection, onDismiss: playPending) { selection in
                IOSLiveProgrammeSheet(selection: selection) { pendingPlay = $0 }
            }
            .liveRecorder(recorder)
            .environmentObject(recorder)
    }

    /// The search tabs, in a row that scrolls sideways: the system's scope bar does not show with the
    /// search field at the bottom, and five names do not fit it.
    private var tabBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(scopes) { choice in
                    let isSelected = choice == tab
                    Button { scope = choice } label: {
                        Text(choice.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isSelected ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.fill.tertiary), in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
    }

    /// The search tabs, always all of them (an empty one says No Results); Live TV
    /// only with a source, Music only with a library. With the guide alone there is nothing to narrow.
    private var scopes: [SearchTab] {
        guard browse.hasServers else { return [] }
        return SearchTab.allCases.filter {
            switch $0 {
            case .liveTV: hasLiveTV
            case .music: !musicLibraries.libraries.isEmpty
            default: true
            }
        }
    }

    /// The tab shown. With Live TV alone there are no tabs, and the page is all guide.
    private var tab: SearchTab {
        guard browse.hasServers else { return .liveTV }
        return scopes.contains(scope) ? scope : .topResults
    }

    /// A Live TV source is set up; its guide may still be loading.
    private var hasLiveTV: Bool { !liveStore.sources.isEmpty }

    private var hasResults: Bool {
        !topPicks.isEmpty || !shownGuesses.isEmpty || !groups.isEmpty || !shownLiveResults.isEmpty || !shownChannels.isEmpty || !shownRequestable.isEmpty || !shownMusic.isEmpty
    }

    @ViewBuilder
    private var content: some View {
        if !browse.hasServers && !hasLiveTV {
            IOSPlexConnectView()
        } else if trimmedQuery.isEmpty {
            recentSearches
        } else if let error, !hasResults {
            ContentUnavailableView("Couldn’t Search", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !hasResults {
            if isSearching || isGuessing {
                ProgressView()
            } else {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        } else {
            // Each minute, so a program that starts moves from Coming Up to On Now.
            TimelineView(.everyMinute) { context in
                let now = context.date
                List {
                    if !topPicks.isEmpty {
                        Section("Top Results") {
                            ForEach(topPicks) { topRow($0, now: now) }
                        }
                    }
                    if !shownGuesses.isEmpty {
                        Section("Best Guesses") {
                            ForEach(shownGuesses) { item in
                                NavigationLink(value: item) { IOSPlexSearchRow(item: item) }
                            }
                        }
                    }
                    musicSections
                    ForEach(groups) { group($0) }
                    if tab == .liveTV { liveSections(now: now) }
                    if !shownRequestable.isEmpty {
                        Section("Request") {
                            ForEach(shownRequestable) { title in
                                NavigationLink(value: title.mediaItem) { IOSSeerrSearchRow(title: title) }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func group(_ group: SearchResults.Group) -> some View {
        Section(title(of: group)) {
            ForEach(group.items) { item in
                NavigationLink(value: item) { IOSPlexSearchRow(item: item) }
            }
            ForEach(group.people) { person in
                NavigationLink(value: person) { IOSPlexSearchPersonRow(person: person) }
            }
        }
    }

    /// Music found by name: the best few under Top Results, all of it by kind under Music.
    private var shownMusic: [MusicItem] {
        switch tab {
        case .topResults: Array(results.music.prefix(6))
        case .music: results.music
        default: []
        }
    }

    @ViewBuilder
    private var musicSections: some View {
        if tab == .topResults {
            musicSection("Music", shownMusic)
        } else {
            musicSection("Artists", shownMusic.filter { $0.kind == .artist })
            musicSection("Albums", shownMusic.filter { $0.kind == .album })
            musicSection("Songs", shownMusic.filter { $0.kind == .track })
        }
    }

    @ViewBuilder
    private func musicSection(_ title: LocalizedStringKey, _ items: [MusicItem]) -> some View {
        if !items.isEmpty {
            Section(title) { ForEach(items) { IOSMusicSearchRow(item: $0) } }
        }
    }

    /// A Top Results entry: a title as its usual row, a program as its Live TV row.
    @ViewBuilder
    private func topRow(_ result: SearchTopResult, now: Date) -> some View {
        switch result {
        case .title(let item):
            NavigationLink(value: item) { IOSPlexSearchRow(item: item) }
        case .live(let live):
            liveRow(live, now: now)
        }
    }

    /// The best matches across kinds, for Top Results (`SearchTopResults`); the scopes hold the rest.
    private var topPicks: [SearchTopResult] {
        guard tab == .topResults else { return [] }
        let titles = results.titles
        return SearchTopResults.pick(trimmedQuery, titles: titles.filter { $0.kind == .movie || $0.kind == .show },
                                     episodes: titles.filter { $0.kind == .episode || $0.kind == .season },
                                     live: liveResults)
    }

    /// The channels found, then what is on now and what starts later. The channels listed already
    /// say what is on, so On Now leaves them out.
    @ViewBuilder
    private func liveSections(now: Date) -> some View {
        let listed = Set(shownChannels.map(\.id))
        let onNow = shownLiveResults.filter { $0.isOnNow(at: now) }.compactMap { $0.leavingOut(channelIDs: listed) }
        let later = shownLiveResults.filter { $0.isUpcoming(at: now) }
        if !shownChannels.isEmpty {
            Section("Channels") {
                channelRows(now: now)
                if liveChannels.count > shownChannels.count {
                    Button("Show All \(liveChannels.count) Channels") { showsAllChannels = true }
                }
            }
        }
        if !onNow.isEmpty {
            Section("On Now") { ForEach(onNow) { liveRow($0, now: now) } }
        }
        if !later.isEmpty {
            Section("Coming Up") { ForEach(later) { liveRow($0, now: now) } }
        }
    }

    /// One channel a row on iPhone, two on iPad.
    private func channelRows(now: Date) -> some View {
        let columns = sizeClass == .regular ? 2 : 1
        let rows = stride(from: 0, to: shownChannels.count, by: columns).map {
            Array(shownChannels[$0..<min($0 + columns, shownChannels.count)])
        }
        return ForEach(rows, id: \.first?.id) { row in
            HStack(spacing: 24) {
                ForEach(row) { channelButton($0, now: now) }
                if row.count < columns { Color.clear.frame(maxWidth: .infinity) }
            }
        }
    }

    private func channelButton(_ channel: UnifiedChannel, now: Date) -> some View {
        let program = liveStore.program(for: channel, at: now)
        return Button { playback.playLive(channel) } label: {
            IOSLiveChannelSearchRow(channel: channel, program: program, next: liveStore.getNextProgram(for: channel), now: now)
        }
        .buttonStyle(.plain)
        .contextMenu {
            IOSLiveMenuContent(sections: LiveMenu.sections(
                channel: channel, program: program, recorder: recorder,
                watch: { playback.playLive($0) }, details: { liveSelection = $0 }
            ).filter { !$0.isEmpty })
        }
    }

    /// On now plays the channel; anything later opens its details. The menu adds the other channels showing it.
    private func liveRow(_ result: LiveSearchResult, now: Date) -> some View {
        let featured = result.featured
        return Button {
            if result.isOnNow(at: now) {
                playback.playLive(featured.channel)
            } else {
                liveSelection = LiveProgrammeSelection(channel: featured.channel, program: featured.program)
            }
        } label: {
            IOSLiveSearchRow(result: result, now: now)
        }
        .foregroundStyle(.primary)
        .contextMenu {
            IOSLiveMenuContent(sections: LiveMenu.sections(
                channel: featured.channel, program: featured.program, recorder: recorder,
                watch: { playback.playLive($0) }, details: { liveSelection = $0 }
            ) + [LiveMenu.airings(result.otherAirings, now: now) { liveSelection = $0 }].filter { !$0.isEmpty })
        }
    }

    /// The Live TV scope's channels, the first few until Show All.
    private var shownChannels: [UnifiedChannel] {
        guard tab == .liveTV else { return [] }
        return showsAllChannels ? liveChannels : Array(liveChannels.prefix(LiveChannelSearch.shownLimit))
    }

    /// The Live TV scope's sections; Top Results takes its programs into `topPicks`.
    private var shownLiveResults: [LiveSearchResult] { tab == .liveTV ? liveResults : [] }

    /// Only the Live TV results, against the guide as it is now; the servers are not asked again.
    private func refreshLiveResults() async {
        let value = trimmedQuery
        guard !value.isEmpty, hasLiveTV, !isSearching else { return }
        async let channels = liveSearcher.channels(value)
        async let programs = liveSearcher.search(value, limit: LiveProgramSearch.liveTabLimit)
        let live = await (channels: channels, programs: programs)
        guard !Task.isCancelled, value == trimmedQuery else { return }
        liveChannels = live.channels
        liveResults = live.programs
    }

    private func playPending() {
        guard let channel = pendingPlay else { return }
        pendingPlay = nil
        playback.playLive(channel)
    }

    @ViewBuilder
    private var recentSearches: some View {
        if recents.isEmpty, !browse.hasServers {
            // Live TV alone: the guide is all there is to search.
            ContentUnavailableView(
                "Search Live TV",
                systemImage: "magnifyingglass",
                description: Text("Find programs on now and coming up in the Live TV guide.")
            )
        } else if recents.isEmpty {
            ContentUnavailableView(
                "Search Your Libraries",
                systemImage: "magnifyingglass",
                description: Text("Find movies, TV shows, music, people, collections, and genres.")
            )
        } else {
            List {
                Section {
                    ForEach(recents, id: \.self) { term in
                        Button { query = term } label: {
                            Label(term, systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                    }
                    .onDelete { offsets in
                        var updated = recents
                        updated.remove(atOffsets: offsets)
                        recentsRaw = updated.joined(separator: "\n")
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                        Spacer()
                        Button("Clear") { recentsRaw = "" }
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The best guesses go with Top Results.
    private var shownGuesses: [MediaItem] { tab == .topResults ? guesses : [] }

    /// Seerr's results in the chosen scope.
    private var shownRequestable: [SeerrTitle] {
        switch tab {
        case .topResults: requestable
        case .movies: requestable.filter { $0.kind == .movie }
        case .shows: requestable.filter { $0.kind == .tv }
        case .music, .liveTV, .episodes: []
        }
    }

    private var recents: [String] { recentsRaw.split(separator: "\n").map(String.init) }

    /// By kind; with several servers, each server's own, under its name. Top Results lists what has
    /// no scope of its own below its best matches: collections, genres and people.
    private var groups: [SearchResults.Group] {
        guard let libraryScope = tab.libraryScope else { return [] }
        guard tab == .topResults else {
            return SearchResults.groups(results, scope: libraryScope, providerOrder: browse.providerOrder)
        }
        // A collection keeps the titles Top Results had no room for.
        let shown = Set(topPicks.compactMap { if case .title(let item) = $0 { item.ref } else { nil } })
        return SearchResults.groups(results, scope: libraryScope, providerOrder: browse.providerOrder, shown: shown).filter { ![.movies, .shows, .episodes].contains($0.section) }
    }

    private func title(of group: SearchResults.Group) -> String {
        let kind = switch group.section {
        case .movies: String(localized: "Movies")
        case .shows: String(localized: "TV Shows")
        case .episodes: String(localized: "Episodes & Seasons")
        case .people: String(localized: "People")
        case .collection(let name): String(localized: "\(name) · Collection")
        case .genre(let name): String(localized: "\(name) · Genre")
        }
        return group.providerID.flatMap { browse.labels.badge(providerID: $0) }.map { "\(kind) · \($0)" } ?? kind
    }

    private func remember(_ term: String) {
        guard !term.isEmpty else { return }
        let updated = [term] + recents.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentsRaw = updated.prefix(10).joined(separator: "\n")
    }

    private func search() async {
        let value = trimmedQuery
        let revision = searchRevision
        error = nil
        guard !value.isEmpty, browse.hasServers || hasLiveTV else {
            results = SearchHits()
            guesses = []
            liveResults = []
            liveChannels = []
            requestable = []
            isSearching = false
            return
        }
        isSearching = true
        let guide = liveStore.programSearchToken
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        // Only the guide already loaded: Search never loads more of it.
        async let foundChannels = liveSearcher.channels(value)
        async let foundPrograms = liveSearcher.search(value, limit: LiveProgramSearch.liveTabLimit)
        let live = await (channels: foundChannels, programs: foundPrograms)
        guard !Task.isCancelled else { return }
        if value != liveQuery { showsAllChannels = false }
        liveQuery = value
        liveChannels = live.channels
        liveResults = live.programs
        requestable = []
        guard browse.hasServers else {
            results = SearchHits()
            isSearching = false
            if liveStore.programSearchToken != guide { await refreshLiveResults() }
            return
        }
        async let seerr = SeerrCatalog.search(value)
        var libraryError: String?
        do {
            let hits = try await SearchResults.search(value, providers: browse.searchProviders)
            guard !Task.isCancelled, revision == searchRevision, value == trimmedQuery else { return }
            results = hits
            #if DEBUG
            results.titles = IOSScreenshotMode.demoItems(results.titles, libraries: browse.libraries)
            #endif
        } catch {
            // A newer keystroke cancelled this request; the next task owns the state.
            if Task.isCancelled || isCancellationError(error) { return }
            guard revision == searchRevision, value == trimmedQuery else { return }
            results = SearchHits()
            libraryError = error.localizedDescription
        }
        async let guessing: Void = findGuesses(value)
        // Seerr answers on its own time; its section joins the results when it does.
        let found = await seerr
        guard !Task.isCancelled, revision == searchRevision, value == trimmedQuery else { return }
        requestable = found
        if SeerrCatalog.takeExpiryNotice() { showExpiry = true }
        error = SeerrCatalog.searchError(libraryError, titles: found)
        isSearching = false
        // The guide moved on while the servers answered.
        if liveStore.programSearchToken != guide { await refreshLiveResults() }
        await guessing
    }

    /// Looks for the title `value` describes, when no title is named like it. Its section joins the
    /// results when it is found.
    private func findGuesses(_ value: String) async {
        guard DescriptionSearch.isWanted(value, titles: results.titles) else {
            guesses = []
            return
        }
        isGuessing = true
        defer { isGuessing = false }
        var found = false
        for await items in DescriptionSearch.shared.guesses(for: value, in: browse.searchProviders.map { .init(provider: $0) }) {
            guard !Task.isCancelled, value == trimmedQuery else { return }
            guesses = items
            found = true
            isGuessing = false
        }
        if !found, !Task.isCancelled { guesses = [] }
    }
}

/// A music result: an artist or album opens its page, a song plays.
private struct IOSMusicSearchRow: View {
    let item: MusicItem

    var body: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: IOSMusicRoute.artist(artist)) { label(String(localized: "Artist")) }
                .contextMenu { IOSMusicArtistMenu(artist: artist) }
        case .album(let album):
            NavigationLink(value: IOSMusicRoute.album(album)) {
                label([String(localized: "Album"), album.artistName].compactMap { $0 }.joined(separator: " · "))
            }
            .contextMenu { IOSMusicAlbumMenu(album: album) }
        case .track(let track):
            IOSMusicTrackRow(track: track, showsArt: true) { MusicActions.play(tracks: [track]) }
        }
    }

    private func label(_ detail: String) -> some View {
        HStack(spacing: 12) {
            IOSMusicArt(url: item.artwork.poster, pixels: 180, symbol: item.kind == .artist ? "music.mic" : "music.note")
                .frame(width: 54, height: 54)
                .clipShape(item.kind == .artist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 6)))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).lineLimit(2)
                Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A person result: round photo, name, then role.
struct IOSPlexSearchPersonRow: View {
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    let person: MediaPerson

    var body: some View {
        let pixels = Int((54 * displayScale).rounded(.up))
        HStack(spacing: 12) {
            IOSPlexImage(url: browse.imageURL(person.imageURL, providerID: person.providerID ?? "", width: pixels, height: pixels))
                .overlay {
                    if person.imageURL == nil {
                        Image(systemName: "person.fill").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: person.name).lineLimit(2)
                if let role = person.role {
                    Text(verbatim: role).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A search result like the TV app's: artwork, title, then kind and year or episode.
struct IOSPlexSearchRow: View {
    @EnvironmentObject private var browse: BrowseStore
    let item: MediaItem

    private var isEpisode: Bool { item.kind == .episode }

    var body: some View {
        HStack(spacing: 12) {
            IOSShellArtwork(url: artworkURL) { Rectangle().fill(.quaternary) }
                .aspectRatio(isEpisode ? 16 / 9 : 2 / 3, contentMode: .fit)
                .frame(width: isEpisode ? 96 : 54)
                .clipShape(.rect(cornerRadius: 6))
                .plexZoomSource(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .lineLimit(2)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var artworkURL: URL? {
        isEpisode
            ? browse.artworkURL(for: item, kind: .thumb, width: 320, height: 180)
            : browse.artworkURL(for: item, kind: .poster, width: 180, height: 270)
    }

    private var detail: String {
        let parts: [String?] = switch item.kind {
        case .movie: [String(localized: "Movie"), item.year.map(String.init)]
        case .show: [String(localized: "TV Show"), item.year.map(String.init)]
        case .season: [String(localized: "Season"), item.seriesTitle]
        case .episode: [item.seriesTitle, item.episodeCode]
        default: []
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}
