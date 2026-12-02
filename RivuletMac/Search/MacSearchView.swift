// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Search across every server, scoped to Top Results or one of the search tabs, with recent searches and
/// results grouped by kind (and by server when several are signed in), and the loaded Live TV
/// guide's programmes. Port of IOSPlexSearchView.
/// Cmd-F is the Go menu's Search item (it selects this row) and focuses the toolbar field here.
struct MacSearchView: View {
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var playback: MacPlaybackController
    @Environment(\.macOpen) private var open
    @AppStorage("macRecentSearches") private var recentsRaw = ""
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
    @FocusState private var fieldFocused: Bool

    var body: some View {
        content
            .navigationTitle("Search")
            .searchable(text: $query, prompt: browse.hasServers
                        ? String(localized: "Movies, Shows, People, and More")
                        : String(localized: "Search Live TV"))
            .searchFocused($fieldFocused)
            .searchScopes($scope) {
                ForEach(scopes) { Text($0.title).tag($0) }
            }
            .onSubmit(of: .search) { remember(trimmedQuery) }
            .task(id: query) { await search() }
            // The guide filling in redraws the Live TV results of a query already typed.
            .task(id: liveStore.programSearchToken) { await refreshLiveResults() }
            .onAppear { fieldFocused = true }
            .onReceive(NotificationCenter.default.publisher(for: .macFocusSearch)) { _ in fieldFocused = true }
            // Opening a result pushes over this view; that is when the query counts as a recent search.
            .onDisappear { if hasResults { remember(trimmedQuery) } }
            .sheet(item: $liveSelection, onDismiss: playPending) { selection in
                MacLiveProgrammeSheet(selection: selection) { pendingPlay = $0 }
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
        if trimmedQuery.isEmpty {
            recentSearches
        } else if let error, shownLiveResults.isEmpty {
            MacErrorView(title: "Couldn’t Search", message: error) { await search() }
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
                .listStyle(.inset)
            }
        }
    }

    private func group(_ group: SearchResults.Group) -> some View {
        Section(title(of: group)) {
            ForEach(group.items) { item in
                MacTileButton(item: item) { MacSearchRow(item: item) }
                    .listRowSeparator(.visible)
            }
            ForEach(group.people) { person in
                Button { open(.person(person, providerID: person.providerID ?? "")) } label: {
                    MacSearchPersonRow(person: person)
                }
                .buttonStyle(.plain)
                .listRowSeparator(.visible)
            }
        }
    }

    /// A Top Results entry: a title as its usual row, a programme as its Live TV row.
    @ViewBuilder
    private func topRow(_ result: SearchTopResult, now: Date) -> some View {
        switch result {
        case .title(let item):
            MacTileButton(item: item) { MacSearchRow(item: item) }
                .listRowSeparator(.visible)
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
            MacLiveSearchRow(result: result, now: now)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.visible)
        .contextMenu {
            MacLiveMenuContent(sections: LiveMenu.sections(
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
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Remove") { forget(term) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                        Spacer()
                        Button("Clear") { recentsRaw = "" }
                            .buttonStyle(.link)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.inset)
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

    private func forget(_ term: String) {
        recentsRaw = recents.filter { $0 != term }.joined(separator: "\n")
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
        } catch {
            // A newer keystroke cancelled this request; the next task owns the state.
            if Task.isCancelled || isCancellationError(error) { return }
            self.error = error.localizedDescription
        }
        isSearching = false
    }
}

/// A person result: round photo, name, then role.
struct MacSearchPersonRow: View {
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.displayScale) private var displayScale
    let person: MediaPerson
    @State private var hovering = false

    var body: some View {
        let pixels = Int((54 * displayScale).rounded(.up))
        HStack(spacing: 12) {
            MacImage(url: browse.imageURL(person.imageURL, providerID: person.providerID ?? "", width: pixels, height: pixels))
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
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(hovering ? 0.6 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// A result row: artwork, title, then kind and year or episode.
struct MacSearchRow: View {
    let item: MediaItem
    @State private var hovering = false

    private var isEpisode: Bool { item.kind == .episode }
    private var width: CGFloat { isEpisode ? 112 : 54 }

    var body: some View {
        HStack(spacing: 12) {
            MacItemArtwork(item: item, kind: isEpisode ? .thumb : .poster,
                           width: width, aspectRatio: isEpisode ? 16 / 9 : 2 / 3)
                .aspectRatio(isEpisode ? 16 / 9 : 2 / 3, contentMode: .fit)
                .frame(width: width)
                .clipShape(.rect(cornerRadius: 6))
                .macWatchState(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .lineLimit(2)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(hovering ? 0.6 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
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
