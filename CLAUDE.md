# Rivulet - Claude Context

Rivulet is a tvOS and iOS media client for Plex, Jellyfin, Emby and IPTV. The primary surfaces (Home, Library, Search, Discover, Media Detail, the preview carousel, Person detail, Music, and the player chrome) are **UIKit**, as is Settings; SwiftUI remains for thin navigation shells and Live TV slots.

**UIKit is the default. Do not add SwiftUI to a primary surface.** When you find SwiftUI in one, assume it is a leftover and check reachability before building on it.

**The rule covers enhancements, not just new surfaces.** A substantial addition to
an existing SwiftUI file on a UIKit surface is a signal to port that file, not to
extend it. The player's render layers count as a UIKit surface: being
non-interactive kept SwiftUI overlays there from fighting the focus engine, which
is the only reason they survived as long as they did.

**A clean SwiftLint run does not mean you complied.** The
`swiftui_import_on_uikit_surface` rule only scans paths matching
`Views/**/UIKit/**`. Everything under `Views/Player/`, `Views/Player/Aether/`, and
`Services/**` is invisible to it. Judge by the surface the code renders on, not by
whether the linter fired.

**Detail is UIKit, with no SwiftUI fallback.** Every route lands on the same two surfaces: `MediaItemDetailPageViewController` for episodes, `PreviewCarouselViewController(standaloneDetail:)` for everything else. That holds for in-app taps, tile-menu "More Info" / "Go to …", hero Info, and `rivulet://detail` deep links from Top Shelf / Siri (`TVSidebarView.presentDetailForDeepLink`). The old SwiftUI `MediaDetailView` + `MediaItemContextMenu` + `SummarySheet` are **deleted** (`c0b0bf7`); if you find a comment referencing them, it is stale.

The video player is **AetherPlayer** — an adapter around AetherEngine (FFmpeg demux + HLS-fMP4 remux + AVPlayer, with HDR10+ / HLG / EAC3+JOC Atmos, plus a software sample-buffer backend for AV1 / VP9 / MPEG-2 / VC-1 / MPEG-4p2). It is the only player: VOD **and** Live TV. Video MUST render through the engine surface (`AetherVideoSurfaceView` → `engine.bind(view:)`), never an AVPlayerLayer on `currentAVPlayer`. The only other path is `hls`: AVPlayer on a Plex server transcode, used when no direct-play URL exists or as the fallback after an Aether startup failure. `ContentRouter.plan(...)` picks aether vs hls per item. (RPlayer and the localRemux/avPlayerDirect routes have been removed — see git history.)

## Quick Reference

- **Platform**: tvOS 26+ (Apple TV)
- **Language**: Swift 6 compiler, Swift 5 language mode (`SWIFT_VERSION = 5.0`, MainActor default isolation). The ~280 actor-isolation warnings are cleared file by file before the mode flips: Swift 6 mode adds runtime isolation checks that crash instead of warn.
- **UI Framework**: UIKit for the primary surfaces (see above); SwiftUI for the rest
- **Video Player**: AetherPlayer for VOD and Live TV; AVPlayer only for the `hls` route (server transcode, primary-when-no-direct-URL or Aether fallback). See `Docs/RIVULET_PLAYER.md`.
- **AetherEngine**: **upstream** SwiftPM dependency (`superuser404notfound/AetherEngine`), pinned `exactVersion`, with only the `DolbyVisionFelCurves` trait committed. **There is no fork**: engine fixes need an upstream release or a host-side workaround; do not propose editing engine sources. Bump it with the `aether-update` skill, and every bump gets a changelog line. FFmpeg + libdovi arrive only through Aether. Do not raise `TVOS_DEPLOYMENT_TARGET` (26.0). Details: `Docs/agent/player.md`.
- **Design Guide**: See `Docs/DESIGN_GUIDE.md` for UI/UX patterns
- **Repo is public**: keep commit messages short and plain; no internal detail.

## Layout and platform boundary

`RivuletCore/` compiles into all three app targets (not a module). `Rivulet/` is the tvOS app, `RivuletiOS/` iOS, `RivuletMac/` native macOS, plus `TopShelfExtension/` and `AssetPackExtension/`. All use buildable folders: a file joins its targets by where it sits, so never hand-edit `project.pbxproj` to add one.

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

- **The app folders hold GUI; logic lives in `RivuletCore/`**, from the first commit, even when only one app ships it.
- **There is exactly one Plex client** (in `RivuletCore/`). No endpoint code in the iOS or Mac folders, and never a second decoder for a Plex endpoint in an app folder.
- **Do not widen the set of files that `import AetherEngine`** to reach a new engine API. Map engine values to host types in `AetherPlayer` (tvOS, iOS and Mac each have one, so a mapping fix lands in all three). Never add player input handling to VOD or Live TV alone.

**Every user-facing feature is built for both apps and for every server type each
app supports**: Plex, Jellyfin and Emby on both apps (IPTV where it applies). A feature that leaves a platform or a server out says so in the commit
message, and a standing exception is listed below. A gap nobody wrote down is a bug.

Check the standing exceptions in `Docs/agent/project-layout.md` before adding or skipping one.

## Build and test

One-time: `cp RivuletCore/Config/Secrets.swift.template RivuletCore/Config/Secrets.swift` (gitignored, required by the apps).

```bash
# Build for tvOS Simulator
xcodebuild -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' build

# Build for device
xcodebuild -scheme Rivulet -destination 'platform=tvOS,name=My Apple TV' build

# Run the full unit test suite (RivuletTests, XCTest, @testable import Rivulet)
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV'

# Run a single test class or method
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' \
  -only-testing:RivuletTests/MediaItemTests
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' \
  -only-testing:RivuletTests/MediaItemTests/test_id_returnsRef
```

```bash
xcodebuild -project Rivulet.xcodeproj -scheme "Rivulet iOS" -destination 'generic/platform=iOS' build
xcodebuild -project Rivulet.xcodeproj -scheme "Rivulet Mac" \
  -destination 'platform=macOS,arch=arm64' build CODE_SIGNING_ALLOWED=NO
swiftlint lint --strict
```

- There is no CI test run, and the build checks are manual. A change to `RivuletCore/**` or the project file must be built locally for all three apps before it merges. A changed `PlayerBackend` or other shared protocol also needs `xcodebuild test` on "Rivulet iOS" and "Rivulet Mac": their test stand-ins break without failing an app build.
- SwiftLint has every stock rule off, only project rules. Do not add stock rules.
- Local Xcode must match `.xcode-version`; bump the pin in the same commit as an Xcode upgrade.
- **No `.metal` files**: ship shader source and compile at runtime with `makeLibrary(source:)`.
- The Simulator does not fully mimic Apple TV, especially focus. Treat Simulator-only verification of focus/remote changes as provisional and say so.
- `Docs/` is gitignored; some files are force-added. `Docs/RIVULET_PLAYER.md`, `Docs/DESIGN_GUIDE.md` and `.claude/` skills are maintainer-local. If one is missing, say so rather than guessing.

## Traps

- **Never send a Plex server request through `URLSession.shared`**: it fails on servers reached by raw IP (#314, #337). Never send the token before `/identity` returns the right `machineIdentifier`.
- **Never send stream URLs to Sentry or logs**: IPTV paths embed credentials and Plex URLs carry tokens. Use `SensitiveDataRedactor.safeURLString`. Never put a reply body from Xtream `player_api.php` in a log (it echoes the password).
- **Never put a secret in `NSUbiquitousKeyValueStore`** (unencrypted on disk).
- Testing playback writes to the real server: use a demo or test library.
- A new Plex write endpoint must call `forgetRecentReads()`.
- `WatchProgressPolicy` is the only definition of resume point and progress. Do not add another.
- Video renders through `AetherVideoSurfaceView` (`engine.bind(view:)`), never an AVPlayerLayer on `currentAVPlayer`.
- UIKit context menus (long-press) are dead on tvOS 26; use the existing `TileMenuPopupViewController`.
- tvOS focus and remote input have solved, unguessable traps: use the `rivulet-tvos-uikit` skill and `Docs/agent/focus-and-input.md`. Every surface must handle both swipes and arrow presses.
- A settings row's `key:` is not wired by adding the row: grep that a reader exists.
- User-visible strings go through the String Catalog; display text is never an id (`Docs/agent/settings-and-localization.md`).
- Changelog keys are `"version (build)"` and a wrong build number fails silently: read `Docs/agent/release-build-review.md` before tagging.
- PR reviews assess both technical correctness and fit, and re-check the head SHA right before posting.

## Index

Read the doc before touching that area.

| Topic | Doc | Read before touching |
|---|---|---|
| Project tree, parity exceptions, key files | `Docs/agent/project-layout.md` | finding a file, or shipping a feature on only some apps/servers |
| Platform boundary, host injection, Mac app | `Docs/agent/platform-boundary.md` | `RivuletCore/`, iOS or Mac code, anything shared |
| Focus, remote input, menus, overlays | `Docs/agent/focus-and-input.md` | focus, presses, swipes, popups, scrolling |
| Sidebar, profiles, Top Shelf, deep links | `Docs/agent/navigation.md` | the shell, profile picker, Apple TV users, `rivulet://` |
| Player, routing, HDR/DV, engine | `Docs/agent/player.md` | playback, `AetherPlayer`, `ContentRouter`, AetherEngine version |
| Captions, subtitles, content filter | `Docs/agent/subtitles-and-content-filter.md` | cues, libass, generated subtitles, muting/skipping |
| Live TV, IPTV, Plex tuners | `Docs/agent/live-tv.md` | guide, tuning, multiview, Xtream |
| Watch Together | `Docs/agent/watch-together.md` | rooms or sync |
| Artwork, grid, images, design | `Docs/agent/ui-and-design.md` | layout, card art, image loading, any new UI |
| Jellyfin, Emby, multi-server, photos, folders | `Docs/agent/media-servers.md` | providers, merged rows, photo or folder libraries |
| Seerr requests | `Docs/agent/seerr.md` | requests, Seerr sign-in, detail pages of titles not in the library |
| Plex API gotchas, Discover API | `Docs/agent/plex-api.md` | any Plex endpoint, search, paging, watchlist |
| Watch state, timeline reporting | `Docs/agent/watch-state.md` | progress, scrobble, Continue Watching refresh |
| Settings and localization | `Docs/agent/settings-and-localization.md` | a setting row or any user-visible string |
| iCloud sync | `Docs/agent/icloud-sync.md` | sync, accounts, sign-out |
| Changelog, build/CI, PR review | `Docs/agent/release-build-review.md` | release notes, tagging, CI scripts, reviewing a PR |
| Sentry / GlitchTip | `Docs/agent/diagnostics.md` | error reporting, telemetry, traces |
