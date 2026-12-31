# Platform boundary (tvOS / iOS / Mac)

## Platform Boundary (tvOS / iOS)

Buildable folders set the memberships. `Rivulet/` is the tvOS app.
`RivuletiOS/` is the iOS/iPadOS app. `RivuletCore/` is compiled into both (and into `RivuletMac/`). All
of them are `PBXFileSystemSynchronizedRootGroup`s, so a file joins its targets by
where it sits on disk and never needs a project edit. Do not add shared code by
hand-listing `PBXBuildFile` entries in the iOS target: that list has to be
maintained inside `project.pbxproj`, which is the worst merge surface in the repo.

**Shared code contains no `#if os(...)`.** That single rule is the boundary, and
it is the only thing keeping the iOS app from taxing tvOS work. It is
lint-enforced: `platform_conditional_in_shared_code` in `.swiftlint.yml` errors
on any platform directive under `RivuletCore/`. When a shared
file needs a platform branch, the file is in the wrong place: lift the
platform-specific part out into `Rivulet/` or `RivuletiOS/`. Do not add the
ifdef. PR 284 arrived with both failure modes and they are the worked examples:
an `#if os(tvOS)` around `M3UParser.toUnifiedChannel` (the fix is to move that
extension next to `UnifiedChannel`, after which the parser needs no conditional
at all), and an `#if os(iOS)/#else` wrapping two unrelated `AetherPlayer`
classes in one 1799-line file (the fix is two files).

### What qualifies as shared

The test is **"must a bug found on one platform be fixed on both?"**, not "does
it compile everywhere."

Yes, so it belongs in `RivuletCore/`: anything encoding how Plex or IPTV
actually behaves. `PlexNetworkManager` (`includeGuids=1`, the three Discover
hosts, account-vs-server token, `includeHttps=1&includeRelay=1`, the transcode
profile params), `Models/Plex/`, `PlexLiveTVProvider` + `PlexLiveTVModels` + the
timeline keepalive, `WatchProgressPolicy`, `ContentRouter`, `TrackIntent`,
`MediaTrack`, `StreamBodyClassifier`, the IPTV parsers, `Services/Security/`,
`RivuletCore/MediaProvider/`, `CacheManager`, `LibraryGUIDIndex`, `PlexAuthManager`,
`LiveTVDataStore`.

No, so it stays in `Rivulet/`: all of `Views/` (focus engine, morphs, Siri
Remote), `Services/Input/`, `Services/Focus/`, the Top Shelf composer and
extension, `Services/Siri/`, `DisplayCriteriaManager` (`AVDisplayManager` is
tvOS-only), and `PlexDataStore` — it carries tvOS-home-shaped state (the
`mergedItems` cache, the Continue Watching merge), so iOS goes through
`RivuletCore/MediaProvider/` instead.

**An import of UIKit or SwiftUI does not make a file tvOS-only.** Both exist on
iOS, and `ObservableObject` / `@Published` are the only reason most of the
service layer imports them. Of ~33k lines across `Services/` and `Models/`,
exactly four files touch genuinely tvOS-only API: the three in `Services/Input/`
plus `DisplayCriteriaManager`. Judge by tvOS-only frameworks (`TVServices`,
`TVUIKit`, `AVDisplayManager`) and focus/press API, nothing else.

Move existing files into `RivuletCore/` when a slice actually needs them, not
speculatively. The list above is the destination, not a migration order.

**The app folders hold GUI; logic lives in `RivuletCore/`, even when only one
app ships it.** `Rivulet/` and `RivuletiOS/` are for views, input, focus, and
stores shaped for one app's screens. Server and API behavior, rules, mapping and
non-UI state go in `RivuletCore/` from the first commit, built on the shared
types (`MediaItem`, `MediaProvider`) or generic over the item type. #87 is the worked example of getting
this wrong: multi-server discovery and the Continue Watching merge landed in
the tvOS folder and had to be lifted before iOS could use them.

The Plex stack is already across: `PlexNetworkManager`, `PlexAuthManager`,
`PlexUserProfileManager`, `Models/Plex/`, the TMDB client, `IntroDBClient`,
`WatchProgressPolicy`, the attested `URLSession`, and the Sentry startup.
So is the Live TV stack: `LiveTVDataStore`, `PlexLiveTVProvider` + the timeline
keepalive, `IPTVProvider`, `DispatcharrService`, `LiveTVSourceConnector` (the
verify-then-add behind both apps' add-source forms) and `LiveShelves` (What's On
rows). **There is exactly one Plex client.** `RivuletCore/Client/` holds
`PlexSession` (Plex sign-in, profile, server choice and the Plex playback
path) and `BrowseStore` (every server's content over `MediaProviderRegistry`
and the shared `HomeFeed`), used by both iOS and Mac. No endpoint code in the
iOS or Mac folders. Never add a second decoder for a Plex endpoint to an app folder; a bug fixed in the shared client must be the fix
for both apps.

### Host injection instead of platform conditionals

Where shared code genuinely differs per platform, the app injects the
difference at launch — the shared file stays free of `#if os(...)` and of
references to per-platform types:

- `PlexAPI.platform` / `PlexAPI.deviceName` are `static var`s defaulting to
  the tvOS values; `RivuletiOSApp.init` overrides them before any request is
  built. Not `UIDevice.systemName`, which splits iPads across "iOS"/"iPadOS".
- `PlexAuthManager.onAuthenticated` / `.onSignedOut` and
  `PlexUserProfileManager.onProfileChanged` / `.onInitialProfileSelected` are
  closures the host sets at launch (tvOS → `PlexDataStore`, iOS →
  `PlexSession`). The managers own identity; content stores are per
  platform. `onAuthenticated` is awaited on purpose — it prefetches the
  libraries the tvOS sidebar needs on its first build.
- `SentryStartup.start(platform:)` takes the platform from the caller for the
  same reason.

RivuletCore is compiled into each app target, not built as a module, so
`internal` visibility spans the whole target and no `public` is needed. That
also means an extension on a shared type inside `RivuletiOS/` is not a
retroactive conformance.

### Mac app (native, `RivuletMac/`)

Scheme `Rivulet Mac`, macOS 27+ (App Attest, so Discover, needs 27 on a Mac), SwiftUI + AppKit, sandboxed. Same parity rule
as the other apps. Downloads share `RivuletCore/Downloads` (`DownloadCenter`,
`DownloadTransfer`); the app injects `DownloadHost` and `HostPlatform`. It reads the same `RivuletCore/Client`
stores as iOS; only `RivuletMac/Player/AetherPlayer.swift` imports AetherEngine
(a third adapter, so a mapping fix lands in three files until it moves to core).
Captions have no libass layer: LibassBuild ships no macOS slice.

- **Host differences come through `HostPlatform`** (`RivuletCore/Platform/`):
  foreground notification, appearance, video-preview policy and app icon,
  installed by `UIKitHostPlatform.swift` on tvOS/iOS and `AppKitHostPlatform.swift`
  on Mac. Shared code returns `CGImage`/`CGColor`/`CTFont`, never `UIImage`.
- **`SentryStartup.start(platform:configure:)`**: options that exist only on
  UIKit platforms go in the host's `configure` closure.
- **A focused/scene value must never be a fresh closure per body pass.** It
  republishes, re-renders the root and loops the window toolbar at 100% CPU
  (seen on sidebar toggle). Publish a stable reference box (`MacPageRefresh`,
  `MacShellBox` in `Shell/MacNavigation.swift`).

```bash
xcodebuild -project Rivulet.xcodeproj -scheme "Rivulet Mac" \
  -destination 'platform=macOS,arch=arm64' build CODE_SIGNING_ALLOWED=NO
```

### iOS app on Mac (Designed for iPad)

The iOS app also runs on Apple silicon Macs as **Designed for iPad**, not Mac Catalyst:
the FFmpeg, LibDovi and LibTrueHD xcframeworks under AetherEngine ship no
`maccatalyst` slice and the engine is upstream-only, so Catalyst cannot link
(`SUPPORTS_MACCATALYST = NO`). The Mac runs the iphoneos binary; the only
runtime signal is `ProcessInfo.isiOSAppOnMac`, read in `RivuletiOSApp.init` to
inject `PlexAPI.platform`/`deviceName` and Sentry's `macOS` platform. Build with
`-destination 'platform=macOS,arch=arm64,name=My Mac'` (the `variant=` form
can't take Xcode 27's comma); a local build only launches in the App Store
wrapper layout, so `generic/platform=iOS` is the usual compile check.

### The player split

`AetherPlayer` is three pieces in two homes. The engine mapping (state and track
translation, cue conversion, background→foreground reload, mute persistence
across Aether's internal player swaps) is platform-neutral and belongs in
`RivuletCore`. The `PlayerProtocol` conformance stays tvOS. iOS has its own
adapter, `RivuletiOS/Player/AetherPlayer.swift` (the only iOS file that imports
AetherEngine), driven by `IOSPlaybackController` (PiP, background audio, Now
Playing). The mapping has not moved to `RivuletCore` yet, so a mapping fix
currently lands in both adapters. This is not bookkeeping: keeping both classes in one
file also forced `@preconcurrency import AVFoundation` above the conditional,
which silently loosened Swift 6 Sendable checking on the *shipping tvOS player*
for the iOS half's benefit.

### Folders, not a SwiftPM package

A local `RivuletCore` package would enforce the boundary at compile time, but
every shared symbol would need `public` — a mechanical diff across 170+ files
touching every access modifier. The folder buys the same boundary for a day's
work, and the lint rule above makes the no-`#if` half mechanical. What lint
cannot catch is a shared file quietly referencing a per-platform type; if that
starts happening, the package is the escalation — it is the enforcement
mechanism for a rule that discipline is failing to hold, not an upgrade to
reach for on its own.
