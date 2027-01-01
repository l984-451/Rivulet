// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// Account > Home: what the hero shows, and the way into the rows. The same settings as tvOS's Home pages.
struct IOSHomeSettingsView: View {
    @EnvironmentObject private var browse: BrowseStore
    @State private var confirmingReset = false
    @AppStorage(EasterEggs.key) private var easterEggs = true
    @AppStorage(ThemeMusic.key) private var themeMusic = false
    @AppStorage(UpcomingEpisode.key) private var showsUpcoming = true

    private func title(_ source: HeroSources.Source) -> LocalizedStringKey {
        switch source {
        case .trending: "Trending"
        case .continueWatching: "Continue Watching"
        case .recentlyAdded: "Recently Added"
        case .watchlist: "Watchlist"
        case .favoriteMovies: "Favorite Movies"
        case .favoriteShows: "Favorite TV Shows"
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(HeroSources.Source.allCases.filter { !$0.isFavorites || browse.offersFavorites }, id: \.self) { source in
                    let on = HeroSources.isOn(source)
                    IOSEditableRow(isOn: on, toggle: { HeroSources.set(source, on: !on) }) { Text(title(source)) }
                }
                if !browse.playlistEntries.isEmpty {
                    NavigationLink { IOSHeroPlaylistsView() } label: {
                        let count = browse.playlistEntries.filter { HomePlaylistPins.isPinned(MediaItemRef(providerID: $0.providerID, itemID: $0.playlistID), in: .hero) }.count
                        LabeledContent("Playlists") { if count > 0 { Text(count, format: .number) } }
                    }
                }
            } header: {
                Text("Hero")
            } footer: {
                Text("Choose what the hero shows. Pick more than one to mix them. Turn all off to hide the hero.")
            }

            Section {
                Button("Reset Hero", role: .destructive) { confirmingReset = true }
            }

            Section {
                NavigationLink("Rows") { IOSHomeRowsSettingsView() }
            }

            Section {
                Toggle("Upcoming Episodes", isOn: $showsUpcoming)
            } footer: {
                Text("Lists a TV show's next episodes, with their air dates, after the ones you have.")
            }

            Section {
                Toggle("Theme Music", isOn: $themeMusic)
            } footer: {
                Text("Plays a show's theme song quietly on its details.")
            }

            Section {
                Toggle("Easter Eggs", isOn: $easterEggs)
            } footer: {
                Text("Seasonal surprises on Home, like Year in Review in December.")
            }
        }
        .navigationTitle("Home")
        .confirmationDialog("Reset the Hero?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { HeroSources.reset() }
        } message: {
            Text("The hero shows Trending only, with no playlists.")
        }
    }
}

/// Account > Home > Hero > Playlists: the playlists the hero mixes in.
struct IOSHeroPlaylistsView: View {
    @EnvironmentObject private var browse: BrowseStore

    var body: some View {
        List {
            ForEach(browse.playlistEntries, id: \.id) { pin in
                let ref = MediaItemRef(providerID: pin.providerID, itemID: pin.playlistID)
                let on = HomePlaylistPins.isPinned(ref, in: .hero)
                IOSEditableRow(isOn: on, toggle: {
                    if on { HomePlaylistPins.unpin(ref, in: .hero) } else { HomePlaylistPins.pin(pin, in: .hero) }
                }) { Text(verbatim: browse.labels.badge(providerID: pin.providerID).map { "\(pin.title) (\($0))" } ?? pin.title) }
            }
        }
        .navigationTitle("Hero Playlists")
    }
}

private extension HeroSources.Source {
    var isFavorites: Bool { self == .favoriteMovies || self == .favoriteShows }
}

/// Account > Home > Rows: which rows Home shows and in what order, one list to check and drag as Music's Edit.
struct IOSHomeRowsSettingsView: View {
    @EnvironmentObject private var browse: BrowseStore
    @State private var confirmingReset = false

    var body: some View {
        let entries = browse.homeRowEntries
        List {
            Section {
                ForEach(entries) { entry in
                    IOSEditableRow(isOn: entry.isOn, toggle: { browse.setHomeRow(entry, shown: !entry.isOn, keepingPlace: true) }) {
                        Text(verbatim: entry.title)
                    }
                }
                .onMove { from, to in
                    guard let i = from.first else { return }
                    HomeRowOrder.move(entries[i].id, to: to > i ? to - 1 : to, among: entries.map(\.id))
                }
            } footer: {
                Text("Choose what appears on Home and in what order.")
            }
            Section {
                Button("Reset", role: .destructive) { confirmingReset = true }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Rows")
        .confirmationDialog("Reset Home Rows?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { browse.resetHomeRows() }
        } message: {
            Text("Every row from your servers comes back in the original order. Favorites and playlists are turned off.")
        }
    }
}
