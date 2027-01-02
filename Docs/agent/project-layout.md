# Project layout, parity, key files

## Project Structure

Six code roots. `RivuletCore/` is a buildable folder compiled into ALL THREE app
targets (not a module: `internal` spans each target); `Rivulet/` is the tvOS
app, `RivuletiOS/` the iOS app, `RivuletMac/` the native macOS app, `TopShelfExtension/` the tvOS Top Shelf, and
`AssetPackExtension/` the tvOS Background Assets downloader that fetches the
speech model as an Apple-hosted asset pack (`SpeechModelStore`; Debug builds,
which can't reach Apple hosting, fall back to Hugging Face into Caches; repack
with `Scripts/speech-model-pack.json`). See `platform-boundary.md` for what
goes where.

```
RivuletCore/            # Shared tvOS + iOS + macOS. Client/ (PlexSession, BrowseStore,
│                       #   PlayerBackend/ProviderBackend, ClientHost), Platform/HostPlatform. The ONE Plex client (PlexNetworkManager,
│                       #   PlexAuthManager, PlexUserProfileManager), Models/Plex,
│                       #   TMDB, WatchProgressPolicy, IPTV parsers,
│                       #   Security (attest, keychain), Sentry startup, Secrets,
│                       #   OpenSourceLicenses, Plex watchlist, LiveTV/ (the ONE
│                       #   Live TV stack: LiveTVDataStore, Plex + IPTV providers,
│                       #   LiveTVSourceConnector, LiveShelves), IPTV/ (parsers,
│                       #   DispatcharrService), Playback/ (CaptionAppearance,
│                       #   IntroDBClient), Streaming/ (quality decision, throughput,
│                       #   version ranking), Scores/ (Live TV scoreboard),
│                       #   MediaProvider/ (the backend seam: MediaProvider, PhotoProvider,
│                       #   MusicProvider, registries; Plex/, Jellyfin/ and Emby/ implement
│                       #   it, see media-servers.md), Models/Media, Models/Music,
│                       #   Models/Photos (the agnostic item types).
│                       #   Home/ (Home row visibility and order, playlist pins,
│                       #   hero sources, favorites and playlist rows).
│                       #   Launch/ (the launch splash all three apps play: LaunchSplashAnimation,
│                       #   LaunchSplashStroke, the line that draws the R, and its arrival map
│                       #   LaunchRiverArrivals.bin, written by tools/launch-splash; Launch.xcassets;
│                       #   LaunchSplashGate, when iOS and Mac let it go). The tvOS and iOS launch
│                       #   screens (LaunchScreen.storyboard) show the icon's sky, which it opens on.
│                       #   NO #if os(...), lint-enforced.
RivuletiOS/             # iOS/iPadOS app (SwiftUI). Shell/ (tabs, Account sheet,
│                       #   navigation contract), Plex/ (Home/Library/Detail
│                       #   views; no endpoint code), Search/, Settings/, LiveTV/ (views
│                       #   over the shared LiveTVDataStore), Player/ (iOS
│                       #   AetherPlayer, IOSPlaybackController: PiP, Now Playing),
│                       #   Downloads/ (the list, Live Activity; the download center, transfer
│                       #   session, records and offline progress live in RivuletCore/Downloads),
│                       #   Photos/ (photo library grid and viewer over PhotoListingModel),
│                       #   CarPlay/ (the CarPlay video scene: templates over BrowseStore).
RivuletMac/             # Native macOS app (SwiftUI + AppKit). See "Mac app" and
│                       #   RivuletMac/README-MAC.md (navigation contract, file map).
Rivulet/                # The tvOS app — everything below.
├── Models/
│   ├── Shared/         # TopShelfItem, also compiled into the Top Shelf extension
│   │                   #   (RivuletLink is in RivuletCore/Links/)
│   └── SwiftData/      # Persistent models (Channel, EPGProgram, PlexServer)
├── Services/
│   ├── DeepLinkHandler.swift  # Opens a RivuletLink or Siri activity once the shell is ready
│   ├── MediaProvider/  # tvOS stores over the seam: ServerDataStore (other servers' Home
│   │                   #   rows), PlaylistAvailability (sidebar). The seam is in RivuletCore.
│   ├── Plex/
│   │   ├── (PlexDataStore, …; the Plex client lives in RivuletCore/Plex)
│   │   └── Playback/   # AetherPlayer + routing/remux (see Docs/RIVULET_PLAYER.md),
│   │       │           #   HLSTrustRelay (loopback relay for the hls route)
│   │       ├── Pipeline/     # ContentRouter (routing decisions)
│   │       ├── ContentFilter/ # Local mute/skip filter (see subtitles-and-content-filter.md),
│   │       │                  #   SubtitleImageReader (reads image subtitles on device)
│   │       └── Subtitles/    # LibassRenderer + ASSCompositor (the libass layer), SubtitleCue,
│   │                          #   VTT/SRT/ASS parsers (content-filter only; captions are not app-parsed)
│   ├── LiveTV/         # LiveTVSessionHandoff (store + providers live in RivuletCore/LiveTV)
│   ├── Insights/       # InsightsTriviaClient (in-player cast/trivia panel)
│   ├── Cache/          # CacheManager, ImageCacheManager, TopShelfComposer,
│   │                   #   TopShelfImageCompositor (Top Shelf artwork and logo placement)
│   └── Focus/          # FocusMemory (tvOS section focus restoration)
├── Views/
│   ├── Player/         # UniversalPlayerView, UniversalPlayerViewModel, PlayerContainerViewController,
│   │                   #   AVPlayerLayerView, TrackSelectionSheet, PlayerPresenter
│   │   ├── Aether/     # AetherVideoSurfaceView, AetherSubtitleCue
│   │   ├── Subtitles/  # SubtitleModel (cue store; publishes the active set)
│   │   └── UIKit/      # CaptionOverlayView (the only caption renderer) + ASSOverlayView,
│   │                   #   PlayerRailView, PlayerRailPanelView, PlayerProgressBarView,
│   │                   #   PlayerInfoPaneViews (AVKit info pane: Info card, card rows), UpNextRowState,
│   │                   #   pills (canonical player chrome, cloned from AVKit; DEBUG AVKitScrubProbe measures it),
│   │                   #   PostVideoOverlayView (post-playback / Up Next),
│   │                   #   Insights* views (in-player cast/trivia pane; backed by Services/Insights + TMDB)
│   ├── Media/          # PreviewContext, HeroBackdropSupport, FocusScrollMotion
│   │   ├── UIKit/, PlexHome/UIKit/, MediaDetail/UIKit/, Person/UIKit/, Library/UIKit/, PreviewCarousel/UIKit/
│   │   │              #   The canonical UIKit home/detail/library/person/carousel surfaces.
│   │   │              #   UIKit/Cells/ContinueWatchingCardCache and RivuletCore/Artwork/ContinueWatchingCard{Compositor,Placement} build the
│   │   │              #   Continue Watching card and hold the shared artwork analysis
│   │   └── Hero/       # HeroPlaySession + hero support (SwiftUI HeroBackdropLayer/OverlayContent removed)
│   ├── Music/UIKit/    # MusicLibraryViewController (+ MusicLibrarySidebarView, MusicBrowseViewController),
│   │                   #   MusicAlbumViewController (album and playlist), MusicArtistViewController,
│   │                   #   MusicNowPlayingViewController (+ MusicQueueStripView, MusicLyricsPaneView),
│   │                   #   MusicChrome (the shared primitives), MusicLockupCell, MusicTrackRowCell,
│   │                   #   MusicMenus, MusicPresenter. A measured clone of Apple Music on tvOS 26.
│   ├── Photos/UIKit/   # PhotoLibraryViewController, PhotoGridViewController, PhotoViewerViewController
│   ├── Discover/       # DiscoverViewModel (SwiftUI Discover* views removed; UIKit home renders Discover)
│   ├── LiveTV/         # EPGGuideView + GuideLayoutView (56-style guide), LiveChannelSidebarView (the channel list),
│   │                   #   LiveTVAetherPlayerViewController (UIKit live rail), LiveTVContainerView,
│   │                   #   MultiStreamViewModel; UIKit/: LiveBrowseViewController ("What's On"),
│   │                   #   LiveMultiviewViewController, LiveCardCell, LiveMiniPlayerView
│   ├── Settings/       # SettingsDescriptors, SettingsModels, PlexAuthView
│   │   └── UIKit/      # SettingsContainer/Page VCs, SettingsCell, SettingsPageModels (canonical)
│   ├── Components/     # CachedAsyncImage, GlassRowStyle, WhatsNewView,
│   │                   #   ProfilePickerOverlay (launch gate), ProfileSwitcherPopup (sidebar panel)
│   └── TVNavigation/   # TVSidebarView (tab content, launch gates), RootShellHost,
│       │               #   MenuPressInterceptor, NavigationEnvironment
│       └── UIKit/      # RootShellViewController, ShellSidebarViewController,
│                       #   ShellSidebarModel (the custom sidebar, see navigation.md)
└── Docs/                   # gitignored, maintainer-local (see release-build-review.md)
    ├── RIVULET_PLAYER.md   # Canonical player reference (routing, AetherPlayer + AVPlayer)
    └── DESIGN_GUIDE.md     # UI/UX documentation
```

## Feature parity

**Every user-facing feature is built for both apps and for every server type each
app supports**: Plex, Jellyfin and Emby on both apps (IPTV where it applies). A feature that leaves a platform or a server out says so in the commit
message, and a standing exception is listed below. A gap nobody wrote down is a bug.

Standing exceptions:
- The watchlist is Plex only: Jellyfin and Emby have none (`supportsWatchlist`).
- Delete is offered on an episode in a show or season page's episode list, which animates it out. A detail page never deletes its own title (an episode's page included): it would be left showing what it deleted.
- The pause screen is tvOS only: iOS and the Mac app keep their controls up while paused, as the system player does.
- CarPlay and Apple HomeView are iPhone only, and video only: Apple allows one CarPlay category per app, so music is not offered there.
- The Music page's rows (`MusicHomeModel`: recently played, playlists, most played, mixes, stations) are iOS only so far. Mixes, stations,
  suggestions and Most Played by period are Plex only: Jellyfin and Emby keep a play count and no history, so theirs is all time.
- Music in Search leaves out Jellyfin and Emby on tvOS, which has no pages for their music.
- Start from Beginning on Live TV is Plex only: Jellyfin, Emby and IPTV have no recorder session to join.
- Year in Review on Jellyfin and Emby needs the Playback Reporting plugin (`PlaybackReporting`)
  holding the whole year, and an admin account: the plugin answers 403 to anyone else, and by
  default it deletes rows after 3 months. Without it the servers keep only a last-played date. tvOS draws its own pages; iOS and Mac share `YearInReviewViews`.
- Apple TV users are tvOS and Plex only: only tvOS has device users, and only Plex has Home profiles.
- Picture Position is tvOS only: iOS and the Mac app have no projector setups to line up with. It lives in the player's Playback Options pane (the Picture card), not in Settings, and is not synced. Emby has no preview images, so its bars are read from the engine's stills.

**The iPhone tab bar holds at most five**: Home, the second tab, Library, Live TV (only while a
Live TV source exists, as tvOS's sidebar) and Search. The second tab is Discover unless Account >
Library picks a library for it (`IOSSecondTab`), music included; otherwise music libraries sit
under Library. iPad users can also drag a library into the top bar through the system's tab
customization (`IOSRootView`). Launch reopens the tab used last (`iosLastTab`) and the Library
tab's last library (`iosLastLibrary`).
- **The selected Plex server's providerID is not stable across launches.** Until a server is
  picked in the session, `MediaProviderRegistry` builds it from a hash of the saved URL, which
  changes when the URL does. A stored library id can miss: match the library's id and name too,
  as `IOSRootView.secondLibrary` does.

## Key Files

| Purpose | File |
|---------|------|
| Player container (SwiftUI) | `Views/Player/UniversalPlayerView.swift` |
| Player view model | `Views/Player/UniversalPlayerViewModel.swift` |
| Player container (UIKit chrome) | `Views/Player/PlayerContainerViewController.swift` |
| Player rail UI (UIKit) | `Views/Player/UIKit/PlayerRailView.swift` |
| Rail panel (UIKit) | `Views/Player/UIKit/PlayerRailPanelView.swift` |
| Info pane content (UIKit) | `Views/Player/UIKit/PlayerInfoPaneViews.swift` |
| Player (AetherEngine adapter) | `Services/Plex/Playback/AetherPlayer.swift` |
| Live TV multiview (tiles bind the engine surface) | `Views/LiveTV/UIKit/LiveMultiviewViewController.swift` |
| Routing decisions | `Services/Plex/Playback/Pipeline/ContentRouter.swift` |
| Aether render surface | `Views/Player/Aether/AetherVideoSurfaceView.swift` |
| Music library (sidebar + browse pane) | `Views/Music/UIKit/MusicLibraryViewController.swift` |
| Music Now Playing | `Views/Music/UIKit/MusicNowPlayingViewController.swift` |
| Music shared primitives | `Views/Music/UIKit/MusicChrome.swift` |
| Music menus | `Views/Music/UIKit/MusicMenus.swift` |
| Watch Together room and sync | `RivuletCore/WatchTogether/WatchTogetherSession.swift` |
| Caption renderer | `Views/Player/UIKit/CaptionOverlayView.swift` |
| libass layer (ASS/SSA) | `Views/Player/UIKit/ASSOverlayView.swift` |
| Content filter sources | `Services/Plex/Playback/ContentFilter/ContentFilterSources.swift` |
| Image subtitle reader | `Services/Plex/Playback/ContentFilter/SubtitleImageReader.swift` |
| `hls` route trust relay | `Services/Plex/Playback/HLSTrustRelay.swift` |
| Navigation shell | `Views/TVNavigation/UIKit/RootShellViewController.swift` |
| Sidebar | `Views/TVNavigation/UIKit/ShellSidebarViewController.swift` |
| Sidebar rows (pure) | `Views/TVNavigation/UIKit/ShellSidebarModel.swift` |
| Launch profile picker | `Views/Components/ProfilePickerOverlay.swift` |
| Sidebar profile panel | `Views/Components/ProfileSwitcherPopup.swift` |
| `rivulet://` links | `RivuletCore/Links/RivuletLink.swift` |
| Deep link handling | `Services/DeepLinkHandler.swift` |
| Continue Watching card | `RivuletCore/Artwork/ContinueWatchingCardCompositor.swift` |
| Artwork analysis and scoring | `RivuletCore/Artwork/ContinueWatchingCardPlacement.swift` |
| Home hero backdrop, scrim and motion | `Views/Media/PlexHome/UIKit/HeroBackdropView.swift` |
| Top Shelf logo placement | `Services/Cache/TopShelfImageCompositor.swift` |
| Focus memory | `Services/Focus/FocusMemory.swift` |
| Watch progress rule | `RivuletCore/Models/Media/WatchProgressPolicy.swift` |
| Plex star rating / favorite | `RivuletCore/Models/Plex/PlexUserRating.swift` |
| Plex API | `RivuletCore/Plex/PlexNetworkManager.swift` |
| Backend seam (Plex, Jellyfin, Emby) | `RivuletCore/MediaProvider/MediaProvider.swift` |
| Jellyfin provider | `RivuletCore/MediaProvider/Jellyfin/JellyfinProvider.swift` |
| Emby provider | `RivuletCore/MediaProvider/Emby/EmbyProvider.swift` |
| Glass row styling | `Views/Components/GlassRowStyle.swift` |
| Settings rows / pages | `Views/Settings/UIKit/SettingsPageModels.swift` |
| Player canon docs | `Docs/RIVULET_PLAYER.md` |
| Design patterns | `Docs/DESIGN_GUIDE.md` |
