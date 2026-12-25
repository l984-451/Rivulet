// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// What the Library tab's list has selected; the split view shows it beside the list,
/// or pushes it at compact width.
enum IOSLibrarySelection: Hashable {
    case downloads
    case favorites
    case watchlist
    case library(MediaLibrary)
    case music(MediaLibrary)
    case playlists(providerID: String)
}

/// Library tab: the list as a split view's sidebar, so a regular-width iPhone (iPhone Duo
/// open, Plus and Max in landscape) shows it beside the library. Compact collapses to a stack,
/// and under iPad's top tab bar it is one stack, the list a menu on the bar's Library (`IOSLibraryMenu`).
struct IOSPlexLibrarySplitView: View {
    @Binding var selection: IOSLibrarySelection?
    @Binding var column: NavigationSplitViewColumn
    @Binding var path: NavigationPath
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @ObservedObject private var musicStore = MusicLibraries.shared
    /// Music libraries Settings > Library has not hidden.
    private var musicLibraries: [MediaLibrary] { browse.shownMusic(musicStore.libraries) }

    var body: some View {
        Group {
            // iPad's top tab bar shares its row only with a stack's bar, as on Home. A split view
            // is set below it, its bar in a row of its own and the hero short of the top edge.
            if tabBarPlacement == .topBar { topBarStack } else { splitView }
        }
        // Side by side, or under the top bar, the page is never left empty: a library
        // hidden or gone clears the selection, and the first one takes its place.
        .onChange(of: [sizeClass == .regular, browse.shownLibraries.isEmpty, musicLibraries.isEmpty, selection == nil], initial: true) {
            if sizeClass == .regular, selection == nil,
               let first = browse.shownLibraries.first.map(IOSLibrarySelection.library) ?? musicLibraries.first.map(IOSLibrarySelection.music) {
                selection = first
            }
        }
        // Narrowed with a library beside the list: it stays in front, the list one step back.
        .onChange(of: sizeClass) { was, now in
            if was == .regular, now != .regular, selection != nil { column = .detail }
        }
    }

    private var splitView: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            IOSPlexLibrariesView(selection: pick)
        } detail: {
            NavigationStack(path: $path) {
                detail(topBar: false).iosPlexDestinations()
            }
            // A new selection is a new page: library grids keep their items in view state. The id sits on
            // the stack, not its root: swapping the root on a reopen cancelled the new page's loads (#701).
            .id(selection)
        }
    }

    /// The list has no column here: the top bar's Library opens it as a menu.
    private var topBarStack: some View {
        NavigationStack(path: $path) {
            detail(topBar: true).iosPlexDestinations()
        }
        .id(selection)
    }

    /// A pick in the list starts the detail over. A selection set from outside
    /// (the sidebar's library tab folding in at compact width) keeps its pushed pages.
    private var pick: Binding<IOSLibrarySelection?> {
        Binding(get: { selection }, set: { picked in
            if picked != selection { path = NavigationPath() }
            selection = picked
        })
    }

    /// Under the top bar the page is the tab's root, so it carries the avatar as Home's does.
    @ViewBuilder
    private func detail(topBar: Bool) -> some View {
        switch selection {
        case .downloads: IOSDownloadsView(showsAccount: topBar)
        case .favorites: IOSFavoritesView(showsAccount: topBar)
        case .watchlist: IOSWatchlistView(showsAccount: topBar)
        case .library(let library): IOSLibraryPage(library: library, showsAccount: topBar)
        case .music(let library): IOSMusicLibraryPage(library: library, showsAccount: topBar)
        case .playlists(let providerID): IOSPlexPlaylistsView(providerID: providerID, showsAccount: topBar)
        case nil where topBar:
            // No list beside it to say why nothing is open: sign in, loading, or what failed.
            ScrollView { IOSLibrariesStatus().containerRelativeFrame([.horizontal, .vertical]) }
                .refreshable { await browse.refresh() }
                .navigationTitle("Library")
                .toolbar { IOSAccountToolbarItem() }
        case nil: ContentUnavailableView("Choose a Library", systemImage: "rectangle.stack")
        }
    }
}

/// The Library tab's list as a menu, hung from iPad's top tab bar: Downloads, then each
/// server's libraries and playlists, the open one checked.
struct IOSLibraryMenu: View {
    let selection: IOSLibrarySelection?
    let pick: (IOSLibrarySelection) -> Void
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var plex: PlexSession
    @AppStorage(IOSLibrarySettingsView.showPlaylistsKey) private var showPlaylists = true
    @AppStorage("showFavoritesTab") private var showFavorites = false
    @ObservedObject private var musicStore = MusicLibraries.shared

    var body: some View {
        // As tall as its rows, scrolling only once they outgrow the screen.
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(Text("Downloads"), icon: "arrow.down.circle", .downloads)
            if showFavorites, browse.offersFavorites {
                row(Text("Favorites"), icon: "heart", .favorites)
            }
            if plex.isSignedIn {
                row(Text("Watchlist"), icon: "bookmark", .watchlist)
            }
            ForEach(browse.libraryGroups(music: musicStore.libraries), id: \.id) { group in
                Divider().padding(.vertical, 6)
                if let name = group.name {
                    Text(name).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.vertical, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(group.libraries) { library in
                    row(Text(verbatim: library.title), icon: library.listIcon, library.selection)
                }
                if showPlaylists, !browse.playlists(providerID: group.id).isEmpty {
                    row(Text("Playlists"), icon: "list.and.film", .playlists(providerID: group.id))
                }
            }
        }
        .padding(.vertical, 8)
        // As wide as the longest name, every row that wide.
        .frame(minWidth: 250)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func row(_ title: Text, icon: String, _ value: IOSLibrarySelection) -> some View {
        Button { pick(value) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).accessibilityHidden(true)
                title.lineLimit(1)
                Spacer(minLength: 16)
                if value == selection { Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true) }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(value == selection ? .isSelected : [])
    }
}

private extension BrowseStore {
    /// The libraries, music included, one group per server, named once there are several, each in the
    /// profile's order. `all` keeps the hidden ones, for Edit.
    func libraryGroups(music: [MediaLibrary], all: Bool = false) -> [(id: String, name: String?, libraries: [MediaLibrary])] {
        let pool = (libraries + photoLibraries + music).filter { all || isSidebarLibraryShown($0) }
        let ids = pool.reduce(into: [String]()) { if !$0.contains($1.providerID) { $0.append($1.providerID) } }
        return ids.map { id in
            (id, ids.count > 1 ? labels.badge(providerID: id) : nil,
             SidebarLibraryOrder.arranged(pool.filter { $0.providerID == id }, order: libraryOrder))
        }
    }
}

private extension MediaLibrary {
    var selection: IOSLibrarySelection { kind == .music ? .music(self) : .library(self) }
    var listIcon: String { kind == .music ? "music.note" : iosIcon }
}

/// The Library tab's list: Downloads, then the server's movie and TV libraries.
/// Downloads stays reachable signed out or with the server unreachable.
struct IOSPlexLibrariesView: View {
    @Binding var selection: IOSLibrarySelection?
    @EnvironmentObject private var browse: BrowseStore
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var downloads: DownloadCenter
    @AppStorage(IOSLibrarySettingsView.showPlaylistsKey) private var showPlaylists = true
    @AppStorage("showFavoritesTab") private var showFavorites = false
    @ObservedObject private var musicStore = MusicLibraries.shared
    @State private var editing = false
    /// Music libraries Settings > Library has not hidden.
    private var musicLibraries: [MediaLibrary] { browse.shownMusic(musicStore.libraries) }

    var body: some View {
        Group {
            if !browse.hasServers, downloads.visibleRecords.isEmpty {
                IOSPlexConnectView()
            } else {
                List(selection: $selection) {
                    if !editing {
                        Section {
                            NavigationLink(value: IOSLibrarySelection.downloads) {
                                Label("Downloads", systemImage: "arrow.down.circle")
                            }
                            // The tvOS sidebar's Favorites page, off until Account > Home turns it on.
                            if showFavorites, browse.offersFavorites {
                                NavigationLink(value: IOSLibrarySelection.favorites) {
                                    Label("Favorites", systemImage: "heart")
                                }
                            }
                            // The Plex account's Watchlist, as on tvOS.
                            if plex.isSignedIn {
                                NavigationLink(value: IOSLibrarySelection.watchlist) {
                                    Label("Watchlist", systemImage: "bookmark")
                                }
                            }
                        }
                    }
                    if !browse.hasServers {
                        IOSPlexConnectView().listRowBackground(Color.clear)
                    } else if !editing, videoLibraries.isEmpty, musicLibraries.isEmpty {
                        IOSLibrariesStatus().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                    } else {
                        // One section per server, under its name once there are several.
                        ForEach(browse.libraryGroups(music: musicStore.libraries, all: editing), id: \.id) { group in
                            Section(group.name ?? "") {
                                ForEach(group.libraries) { library in
                                    let shown = browse.isSidebarLibraryShown(library)
                                    NavigationLink(value: library.selection) {
                                        IOSEditableRow(isOn: editing ? shown : nil, toggle: { browse.setSidebarLibrary(library, shown: !shown) }) {
                                            Label(library.title, systemImage: library.listIcon)
                                        }
                                    }
                                    .navigationLinkIndicatorVisibility(editing ? .hidden : .automatic)
                                }
                                .onMove(perform: editing ? { from, to in
                                    var moved = group.libraries
                                    moved.move(fromOffsets: from, toOffset: to)
                                    browse.setLibraryOrder(moved)
                                } : nil)
                                if !editing, showPlaylists, !browse.playlists(providerID: group.id).isEmpty {
                                    NavigationLink(value: IOSLibrarySelection.playlists(providerID: group.id)) {
                                        Label("Playlists", systemImage: "list.and.film")
                                    }
                                }
                            }
                        }
                        // A server that failed is named in its own section; the others still list.
                        if !editing {
                            ForEach(browse.failedServers) { failure in
                                Section { IOSServerFailureBanner(failure: failure).listRowInsets(EdgeInsets()) }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .environment(\.editMode, .constant(editing ? .active : .inactive))
                .refreshable { await browse.refresh() }
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            // Shows, hides and orders the libraries, as Apple Music's Library Edit.
            if browse.hasServers {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                        .fontWeight(editing ? .semibold : .regular)
                }
            }
            IOSAccountToolbarItem()
        }
    }

    private var videoLibraries: [MediaLibrary] { browse.shownLibraries }
}

/// Why the Library tab has no library to open: signed out, still loading, or a failed load.
struct IOSLibrariesStatus: View {
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var musicStore = MusicLibraries.shared
    /// Music libraries Settings > Library has not hidden.
    private var musicLibraries: [MediaLibrary] { browse.shownMusic(musicStore.libraries) }

    var body: some View {
        if !browse.hasServers {
            IOSPlexConnectView()
        } else if browse.isLoadingContent {
            ProgressView().padding()
        } else if let error = browse.contentError ?? browse.failedServers.first?.message {
            IOSPlexErrorView(title: "Couldn't Load Libraries", message: error) { await browse.refresh() }
        } else if browse.shownLibraries.isEmpty, musicLibraries.isEmpty {
            ContentUnavailableView("No Libraries", systemImage: "film.stack")
        } else {
            ContentUnavailableView("Choose a Library", systemImage: "rectangle.stack")
        }
    }
}

/// One library: Recommended (its own rows under a hero, like Home), Browse (every title) or
/// Folders (as on disk). The page is remembered per library.
struct IOSPlexLibraryView: View {
    let library: MediaLibrary
    /// Only a tab root shows the avatar; a library pushed from the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @AppStorage private var pageRaw: String
    /// Same key as the tvOS library hero setting.
    @AppStorage("showLibraryHero") private var showHero = true
    @State private var rows: [MediaHub] = []

    enum Page: String, CaseIterable {
        case recommended, browse, folders

        var title: String {
            switch self {
            case .recommended: String(localized: "Recommended")
            case .browse: String(localized: "Browse")
            case .folders: String(localized: "Folders")
            }
        }
    }

    init(library: MediaLibrary, showsAccount: Bool = false) {
        self.library = library
        self.showsAccount = showsAccount
        let initial: Page = library.browsesByFolder ? .folders : .recommended
        _pageRaw = AppStorage(wrappedValue: initial.rawValue, "iosLibraryPage.\(library.settingKey)")
    }

    private var pages: [Page] {
        library.offersFolders(on: browse.provider(for: library.providerID)) ? Page.allCases : [.recommended, .browse]
    }
    private var page: Page { Page(rawValue: pageRaw).flatMap { pages.contains($0) ? $0 : nil } ?? .recommended }
    private var heroItems: [MediaItem] { page == .recommended && showHero ? HomeHero.libraryItems(rows) : [] }

    var body: some View {
        let heroItems = heroItems
        Group {
            switch page {
            case .recommended: IOSPlexLibraryRecommendedView(library: library, rows: $rows, heroItems: heroItems)
            case .browse: IOSPlexLibraryBrowseView(library: library)
            case .folders: IOSFolderListView(library: library)
            }
        }
        .iosPlexHeroChrome(hero: !heroItems.isEmpty, title: browse.labels.title(library.title, providerID: library.providerID))
        .toolbar {
            // A pill beside Back naming the page; it opens the other.
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Page", selection: $pageRaw) {
                        ForEach(pages, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(page.title)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                    .fontWeight(.semibold)
                }
                .accessibilityLabel(Text("Page, \(page.title)"))
            }
            if showsAccount { IOSAccountToolbarItem() }
        }
    }
}

/// Recommended: the library's own rows from its server. They live in the parent,
/// so switching pages and back keeps them.
private struct IOSPlexLibraryRecommendedView: View {
    let library: MediaLibrary
    @Binding var rows: [MediaHub]
    let heroItems: [MediaItem]
    @EnvironmentObject private var browse: BrowseStore
    @State private var isLoading = false
    @State private var error: String?
    @State private var loadedRevision: Int?

    var body: some View {
        Group {
            if !rows.isEmpty {
                IOSPlexHeroFeed(rows: rows, heroItems: heroItems) { await reload() }
            } else {
                ScrollView {
                    placeholder.containerRelativeFrame([.horizontal, .vertical])
                }
                .refreshable { await reload() }
            }
        }
        .task(id: browse.watchStateRevision) {
            guard loadedRevision != browse.watchStateRevision else { return }
            await reload()
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if let error {
            IOSPlexErrorView(title: "Couldn't Load Recommended", message: error, offersDownloads: true) { await reload() }
        } else if isLoading || loadedRevision == nil {
            ProgressView()
        } else {
            ContentUnavailableView("Nothing Recommended", systemImage: library.icon,
                                   description: Text("Switch to Browse to see every title."))
        }
    }

    private func reload(retriesCancellation: Bool = true) async {
        isLoading = true
        defer { isLoading = false }
        do {
            guard let provider = browse.provider(for: library.providerID) else { throw MediaProviderError.unreachable }
            rows = try await HomeFeed.libraryRows(provider, library)
            error = nil
            loadedRevision = browse.watchStateRevision
        } catch let error where isCancellationError(error) && Task.isCancelled {
            // This task was cancelled: its replacement or reappearance loads again.
        } catch let error where isCancellationError(error) && retriesCancellation {
            // The request was cancelled under a live task (#701): ask once more.
            await reload(retriesCancellation: false)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Browse: the whole library as a paged poster grid with Sort and Filter menus.
private struct IOSPlexLibraryBrowseView: View {
    let library: MediaLibrary
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.plexActions) private var actions
    @AppStorage private var sortRaw: String
    /// Default Sort (#736), observed so a page open while it changes follows it.
    @AppStorage(LibraryDefaultSort.key) private var defaultSortRaw = ""
    @State private var filter = LibraryFilter.none
    @State private var filterOptions = LibraryFilterOptions()
    /// Every item's place, filled page by page as the grid scrolls, so the
    /// scroll length is the library's from the first page.
    @State private var slots = PagedSlots<MediaItem>(pageSize: Self.pageSize)
    @State private var error: String?
    /// Query and watch-state revision the grid holds, so a reappearing view
    /// keeps its data and scroll position instead of reloading.
    @State private var loadedQuery: String?
    @State private var loadedRevision: Int?
    @State private var isFetchingFirstPage = false

    private static let pageSize = 90

    init(library: MediaLibrary) {
        self.library = library
        // Empty until sorted by hand: Default Sort (#736) decides.
        _sortRaw = AppStorage(wrappedValue: "", LibrarySortOption.iosKey(library.settingKey))
        _filter = State(initialValue: .remembered(library.settingKey))
    }

    /// The provider's sorts, as on tvOS.
    private var sorts: [LibrarySortOption] {
        let provider = browse.provider(for: library.providerID)
        return IOSLibrarySorts.menu(
            offered: provider?.sortOptions(for: library.kind) ?? LibrarySortOption.expressible(for: library.kind),
            isPlex: provider?.kind == .plex)
    }

    private var sort: LibrarySortOption {
        LibrarySortOption(rawValue: sortRaw)
            ?? LibraryDefaultSort.initial(offered: sorts, fallback: .titleAsc, chosen: LibrarySortOption(rawValue: defaultSortRaw))
    }
    private var sortSelection: Binding<String> { Binding(get: { sort.rawValue }, set: { sortRaw = $0 }) }
    private var queryKey: String { "\(sort.rawValue)|\(filter)" }
    private var unwatchedOnly: Bool { filter.unwatchedOnly }
    /// Genre and Decade apply to movie and TV libraries only.
    private var offersGenreAndDecade: Bool { library.kind == .movies || library.kind == .shows }
    private var genreSelection: Binding<String> {
        Binding(get: { filter.genre?.id ?? "" },
                set: { id in filter.genre = filterOptions.genres.first { $0.id == id } })
    }
    private var decadeSelection: Binding<Int> {
        Binding(get: { filter.decade ?? 0 }, set: { filter.decade = $0 == 0 ? nil : $0 })
    }

    var body: some View {
        Group {
            if slots.slots.isEmpty, let error {
                IOSPlexErrorView(title: "Couldn't Load Library", message: error, offersDownloads: true) { await restart() }
            } else if slots.slots.isEmpty, !slots.claimedPages.isEmpty, !isFetchingFirstPage {
                ScrollView {
                    ContentUnavailableView(
                        unwatchedOnly ? "Nothing Unwatched" : "No Items",
                        systemImage: library.icon
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                }
                .refreshable { await restart() }
            } else if slots.slots.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    IOSPlexPosterGrid(slots: slots.slots, slotAppeared: slotAppeared)
                }
                .refreshable { await refetchLoaded() }
            }
        }
        .toolbar {
            // Shuffle follows the Unwatched filter.
            if library.canShuffle {
                ToolbarItem(placement: .topBarTrailing) {
                    if actions.preparingID == IOSPlexActions.shuffleID(providerID: library.providerID, itemID: library.id) {
                        ProgressView()
                    } else {
                        Button("Shuffle", systemImage: "shuffle") { actions.shuffleLibrary(library, unwatchedOnly) }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: sortSelection) {
                        ForEach(sorts, id: \.self) { Text($0.displayName).tag($0.rawValue) }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $filter.unwatchedOnly) {
                        Text("All").tag(false)
                        Text("Unwatched").tag(true)
                    }
                    if offersGenreAndDecade {
                        if !filterOptions.genres.isEmpty {
                            Picker("Genre", selection: genreSelection) {
                                Text("All").tag("")
                                ForEach(filterOptions.genres, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                            }
                        }
                        if !filterOptions.decades.isEmpty {
                            Picker("Decade", selection: decadeSelection) {
                                Text("All").tag(0)
                                ForEach(filterOptions.decades, id: \.self) { Text(verbatim: LibraryFilter.decadeTitle($0)).tag($0) }
                            }
                        }
                    }
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                }
                .tint(filter.isActive ? .accentColor : nil)
            }
        }
        .onChange(of: filter.unwatchedOnly) { _, on in
            UserDefaults.standard.set(on, forKey: LibraryFilter.unwatchedOnlyKey(library.settingKey))
        }
        .task(id: library.id) {
            guard offersGenreAndDecade, let provider = browse.provider(for: library.providerID) else { return }
            filterOptions = (try? await provider.filterOptions(in: library)) ?? LibraryFilterOptions()
        }
        .task(id: "\(queryKey)|\(browse.watchStateRevision)") {
            // Nothing shown: a first page cancelled when the view left, which may still hold its claim.
            if loadedQuery != queryKey || slots.slots.isEmpty {
                await restart()
            } else if loadedRevision != browse.watchStateRevision {
                await refetchLoaded()
            }
        }
    }

    /// Starts the query over from an empty grid.
    private func restart() async {
        slots = PagedSlots(pageSize: Self.pageSize)
        error = nil
        loadedQuery = queryKey
        loadedRevision = browse.watchStateRevision
        isFetchingFirstPage = true
        defer { isFetchingFirstPage = false }
        slots.claim(0)
        await fetch(0)
    }

    /// Refetches every page fetched so far, in place: a watch-state change or pull to refresh.
    private func refetchLoaded() async {
        loadedRevision = browse.watchStateRevision
        for start in slots.claimedPages { await fetch(start) }
    }

    /// Fetches the page under a tile that just appeared, and the one after it
    /// once the tile is halfway into its page, so scrolling rarely meets a placeholder.
    private func slotAppeared(_ index: Int) {
        for target in [index, index + Self.pageSize / 2] where target < slots.slots.count {
            guard let start = slots.unclaimedPage(containing: target) else { continue }
            slots.claim(start)
            Task { await fetch(start) }
        }
    }

    private func fetch(_ start: Int) async {
        let query = queryKey
        do {
            guard let provider = browse.provider(for: library.providerID) else { throw MediaProviderError.unreachable }
            let page = try await provider.items(
                in: library, sort: sort.seamSort, filter: filter, page: Page(offset: start, limit: Self.pageSize)
            )
            guard query == queryKey else { return }
            slots.fill(page.items, at: start, total: page.total)
            error = nil
        } catch {
            // A newer query has its own slots; only this query's claim is released.
            guard query == queryKey else { return }
            slots.release(start)
            if !isCancellationError(error), slots.slots.isEmpty { self.error = error.localizedDescription }
        }
    }
}
