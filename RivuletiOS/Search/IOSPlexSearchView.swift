// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// The Search tab: the system search field, scopes, recent searches and grouped results, and the
/// loaded Live TV guide's programmes.
struct IOSPlexSearchView: View {
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: IOSPlaybackController
    @AppStorage("iosRecentSearches") private var recentsRaw = ""
    @State private var query = ""
    @State private var scope = SearchTab.topResults
    @State private var results = SearchHits()
    @State private var liveResults: [LiveSearchResult] = []
    @State private var liveSearcher = LiveProgramSearcher()
    @ObservedObject private var liveStore = LiveTVDataStore.shared
    @StateObject private var recorder = LiveRecorder()
    @State private var liveSelection: LiveProgrammeSelection?
    @State private var pendingPlay: UnifiedChannel?
    @State private var isSearching = false
    @State private var error: String?

    var body: some View {
        content
            .navigationTitle("Search")
            .searchable(text: $query, prompt: browse.hasServers
                        ? String(localized: "Movies, Shows, People, and More")
                        : String(localized: "Search Live TV"))
            .searchScopes($scope) {
                ForEach(scopes) { Text($0.title).tag($0) }
            }
            .onSubmit(of: .search) { remember(trimmedQuery) }
            .toolbar {
                IOSAccountToolbarItem()
            }
            .task(id: query) { await search() }
            // The guide filling in redraws the Live TV results of a query already typed.
            .task(id: liveStore.programSearchToken) { await refreshLiveResults() }
            // Opening a result pushes over this view; that is when the query counts as a recent search.
            .onDisappear { if hasResults { remember(trimmedQuery) } }
            .sheet(item: $liveSelection, onDismiss: playPending) { selection in
                IOSLiveProgrammeSheet(selection: selection) { pendingPlay = $0 }
            }
            .liveRecorder(recorder)
            .environmentObject(recorder)
    }

    /// The search tabs as system scopes, always all of them (an empty one says No Results); Live TV
    /// only with a source. With the guide alone there is nothing to narrow.
    private var scopes: [SearchTab] {
        guard browse.hasServers else { return [] }
        return SearchTab.allCases.filter { $0 != .liveTV || hasLiveTV }
    }

    /// A Live TV source is set up; its guide may still be loading.
    private var hasLiveTV: Bool { !liveStore.sources.isEmpty }

    private var hasResults: Bool {
        scope == .topResults ? !topPicks.isEmpty || !peopleGroups.isEmpty : !groups.isEmpty || !shownLiveResults.isEmpty
    }

    @ViewBuilder
    private var content: some View {
        if !browse.hasServers && !hasLiveTV {
            IOSPlexConnectView()
        } else if trimmedQuery.isEmpty {
            recentSearches
        } else if let error, shownLiveResults.isEmpty {
            ContentUnavailableView("Couldn’t Search", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !hasResults {
            if isSearching {
                ProgressView()
            } else {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        } else {
            // Live TV sits after the library's movies and shows, always there, so it never moves.
            let split = groups.firstIndex { $0.section != .movies && $0.section != .shows } ?? groups.count
            // Each minute, so a programme that starts moves from Coming Up to On Now.
            TimelineView(.everyMinute) { context in
                let now = context.date
                let onNow = shownLiveResults.filter { $0.isOnNow(at: now) }
                let later = shownLiveResults.filter { $0.isUpcoming(at: now) }
                // The Live TV scope is all guide; elsewhere the sections say what they are.
                let liveOnly = scope == .liveTV
                List {
                    if scope == .topResults {
                        // The best matches of every kind, then people, found nowhere else.
                        if !topPicks.isEmpty {
                            Section(String(localized: "Top Results")) {
                                ForEach(topPicks) { topRow($0, now: now) }
                            }
                        }
                        ForEach(peopleGroups) { group($0) }
                    }
                    ForEach(groups[..<split]) { group($0) }
                    // What is on now, then what starts later, each its own section.
                    if !onNow.isEmpty {
                        Section(liveOnly ? String(localized: "On Now") : String(localized: "Live TV · On Now")) {
                            ForEach(onNow) { liveRow($0, now: now) }
                        }
                    }
                    if !later.isEmpty {
                        Section(liveOnly ? String(localized: "Coming Up") : String(localized: "Live TV · Coming Up")) {
                            ForEach(later) { liveRow($0, now: now) }
                        }
                    }
                    ForEach(groups[split...]) { group($0) }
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

    /// A Top Results entry: a title as its usual row, a programme as its Live TV row.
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
        guard scope == .topResults else { return [] }
        let titles = results.titles
        return SearchTopResults.pick(trimmedQuery, titles: titles.filter { $0.kind == .movie || $0.kind == .show },
                                     episodes: titles.filter { $0.kind == .episode || $0.kind == .season },
                                     live: liveResults)
    }

    /// People have no scope of their own, so Top Results lists them below its best matches.
    private var peopleGroups: [SearchResults.Group] {
        guard scope == .topResults else { return [] }
        return SearchResults.groups(results, scope: .all, providerOrder: browse.providerOrder)
            .filter { $0.section == .people }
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

    /// The Live TV scope's sections; Top Results takes its programmes into `topPicks`.
    private var shownLiveResults: [LiveSearchResult] { scope == .liveTV ? liveResults : [] }

    /// Only the Live TV results, against the guide as it is now; the servers are not asked again.
    private func refreshLiveResults() async {
        let value = trimmedQuery
        guard !value.isEmpty, hasLiveTV, !isSearching else { return }
        let live = await liveSearcher.search(value, limit: LiveProgramSearch.liveTabLimit)
        guard !Task.isCancelled, value == trimmedQuery else { return }
        liveResults = live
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
                description: Text("Find programmes on now and coming up in the Live TV guide.")
            )
        } else if recents.isEmpty {
            ContentUnavailableView(
                "Search Your Libraries",
                systemImage: "magnifyingglass",
                description: Text("Find movies, TV shows, episodes, people, collections, and genres.")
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

    private var recents: [String] { recentsRaw.split(separator: "\n").map(String.init) }

    /// By kind; with several servers, each server's own, under its name.
    private var groups: [SearchResults.Group] {
        guard scope != .topResults, let libraryScope = scope.libraryScope else { return [] }
        return SearchResults.groups(results, scope: libraryScope, providerOrder: browse.providerOrder)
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
        error = nil
        guard !value.isEmpty, browse.hasServers || hasLiveTV else {
            results = SearchHits()
            liveResults = []
            isSearching = false
            return
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        // Only the guide already loaded: Search never loads more of it.
        let live = await liveSearcher.search(value, limit: LiveProgramSearch.liveTabLimit)
        guard !Task.isCancelled else { return }
        liveResults = live
        guard browse.hasServers else {
            results = SearchHits()
            isSearching = false
            return
        }
        do {
            results = try await SearchResults.search(value, providers: browse.searchProviders)
            #if DEBUG
            results.titles = IOSScreenshotMode.demoItems(results.titles, libraries: browse.libraries)
            #endif
        } catch {
            // A newer keystroke cancelled this request; the next task owns the state.
            if Task.isCancelled || isCancellationError(error) { return }
            self.error = error.localizedDescription
        }
        isSearching = false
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
