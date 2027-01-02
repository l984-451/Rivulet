# Video player (AetherPlayer / AVPlayer)

The video player is **AetherPlayer** — an adapter around AetherEngine (FFmpeg demux + HLS-fMP4 remux + AVPlayer, with HDR10+ / HLG / EAC3+JOC Atmos, plus a software sample-buffer backend for AV1 / VP9 / MPEG-2 / VC-1 / MPEG-4p2). It is the only player: VOD **and** Live TV. Video MUST render through the engine surface (`AetherVideoSurfaceView` → `engine.bind(view:)`), never an AVPlayerLayer on `currentAVPlayer`. The only other path is `hls`: AVPlayer on a Plex server transcode, used when no direct-play URL exists or as the fallback after an Aether startup failure. `ContentRouter.plan(...)` picks aether vs hls per item. (RPlayer and the localRemux/avPlayerDirect routes have been removed — see git history.)

### Video Player Architecture

**AetherPlayer** (an adapter around AetherEngine) is the only player, used for both VOD and Live TV. It conforms to `PlayerProtocol`; video renders through the engine surface via `AetherVideoSurfaceView` (`engine.bind(view:)`), which hosts whichever layer the active backend uses. The app drives a plain `AVPlayer` only on the `hls` route (Plex server transcode). `ContentRouter.plan(...)` returns a `PlaybackPlan { primary, fallbacks }`. Canonical reference: `Docs/RIVULET_PLAYER.md`.

```
UniversalPlayerView (SwiftUI) + PlayerContainerViewController (UIKit chrome)
        │
UniversalPlayerViewModel  ← state, markers, post-video, NowPlaying, route changes
        │
   ContentRouter.plan(...) → PlaybackPlan { primary, fallbacks }
        │
        ├── .aether → AetherPlayer, rendered via AetherVideoSurfaceView (direct-play URL exists; the default)
        └── .hls    → AVPlayer on Plex server transcode (no direct-play URL, or fallback after Aether failure)

Live TV: MultiStreamViewModel instantiates AetherPlayer() per multiview slot, rendered by
         LiveMultiviewTileView through the engine surface. Up to 4 concurrent slots.
```

Key components:
- **`UniversalPlayerView`** / **`UniversalPlayerViewModel`**: SwiftUI container + state. Handles markers, post-video, route changes, NowPlaying. The player chrome itself is UIKit (`Views/Player/UIKit/`).
- **`AetherPlayer`**: `PlayerProtocol` adapter around AetherEngine. Exposes Combine publishers for state, audio/subtitle tracks, and `currentAVPlayer`. Handles HDR10+ / HLG / EAC3+JOC Atmos. `setMuted` persists across Aether's internal player swaps (used by the Live TV grid). Also owns background→foreground recovery: the engine tears its pipeline down on tvOS background and has NO tvOS foreground observer — the host must call `reloadAtCurrentPosition()` (playing user: on foreground; paused user: deferred to play(), because a reload zeroes the clock until playback starts). See `observeAppLifecycle` in AetherPlayer.
  **AetherPlayer is the only file allowed to name an AetherEngine type.** Map
  engine values to host types at the wrapper and publish those; do not widen the
  `import AetherEngine` set to reach a new engine API. `seekEvents` is the worked
  example — `AetherPlayer` maps `SeekEvent` to `SeekHoldEvent` so
  `UniversalPlayerViewModel` stays uncoupled. Putting the `switch` in the view
  model fails to compile ("enum case 'stalled' is not available due to missing
  import of defining module 'AetherEngine'"), and adding the import is the wrong
  fix.
- **`ContentRouter`**: routing decisions → `PlaybackPlan`.

**Playback States** (PlayerProtocol): `.idle`, `.loading`, `.playing`, `.paused`, `.buffering`, `.ended`, `.failed`

**Playback trusts the same certificates as the Plex API session.** One rule,
`PlexCertificateDelegate.trustsServer`: system trust, or else, for a raw IP only, the
valid plex.tv-issued `*.<hash>.plex.direct` certificate that plex.tv lists for the
account's OWN server at that address. Never a DNS name, never a shared server's hash.
It is what `EngineTLS.serverTrustEvaluator` answers with in both `AetherPlayer` adapters.
Connection probes hit `/identity` without a token and must get back the server's
`machineIdentifier` before the token is sent anywhere. AVPlayer has no trust hook, so the tvOS `hls` route goes
through `HLSTrustRelay` (a loopback relay) when system trust refuses the server.
Never send a Plex server request through `URLSession.shared`: it browses fine on
most servers and fails on the ones reached by raw IP (#314, #337).
Theme songs (`MediaProvider.themeSong`, played by `ThemeMusic`) come back as bytes
fetched through each provider's own session for the same reason, never a URL for AVPlayer.

#### Routing policy (VOD)
1. `ContentRouter.plan(...)` returns `PlaybackPlan { primary, fallbacks }`. Route cases: `.aether`, `.hls`.
2. `.aether` — whenever a direct-play URL is available (AetherEngine handles demux + remux + HDR internally; software-decodes AV1 / VP9 / MPEG-2 / VC-1 / MPEG-4p2). DV P7 becomes 8.1 on a DV panel, FEL with its enhancement layer folded into the curves (see "HDR / DV" below).
3. `.hls` — server-side transcode; primary when no direct-play URL exists, and the fallback after an Aether startup failure. `requiresVideoTranscode` codecs force a video transcode (not just remux) on this route.

## Player (AetherPlayer / AVPlayer) on tvOS

VOD is served by AetherPlayer (`aether` route, the default) or AVPlayer (`hls` route: server transcode). Live TV runs on AetherPlayer per grid slot with `LoadOptions.isLive`. AetherEngine does its own demux + HLS-fMP4 remux + HDR handling internally; Rivulet has no app-level FFmpeg layer anymore (the packages are linked transitively through AetherEngine only).

### HDR / DV
- Aether drives `AVDisplayManager.preferredDisplayCriteria` itself (host `DisplayCriteriaManager` stands down on the aether route).
- DV is engine-owned; the RPU stays in the samples and Apple's decoder applies it. P5 is a `dvh1` sample entry with `dvcC` and `CODECS="dvh1.05.LL"`. P8.1 / P8.4 are `hvc1` + `dvvC` with `SUPPLEMENTAL-CODECS="dvh1.08.LL/db1p"` (`/db4h` for 8.4), and the HDMI criteria request `dvh1`. The supplemental only rides the master playlist, which is served once the panel is in HDR, so real DV needs a DV TV plus Match Dynamic Range (or HDR/DV output locked). P7 is converted live to single-layer 8.1 (libdovi) on a DV panel. For FEL the `DolbyVisionFelCurves` trait keeps the stream's own mapping and folds the EL's luma residual into each scene's luma curve, so Apple's decoder applies most of the EL (fine detail and grain are lost). Without DV on the TV, P7 plays the HDR10 base. P8.2 plays its SDR base. Without DV on the TV, 8.x plays its base layer. Rivulet never sets `forceDolbyVisionOnNonDVDisplay`.
  **Settings > Playback > Dolby Vision (#811)** is `DolbyVisionProfile7Mode` (`RivuletCore/Playback/`): FEL Curves (the default), Standard, HDR10, and Dual Layer on a self-build with `buildsFEL`. Each `AetherPlayer` adapter reads it at load and sets `foldsDolbyVisionFEL` (FEL Curves on, the others off, so Standard is the plain mode-2 8.1 conversion), `dolbyVisionHandling` (HDR10 is `.baseLayerOnlyForProfile7`, AE#1157: other Dolby Vision profiles keep DV) and, on tvOS, `preferDualLayerDolbyVision` (Dual Layer, only where the TV takes DV). `hostValues(dualLayerBuilt:)` is the pure mapping. It applies from the next title and is device-local: not in `SyncCatalog`, counted in Settings usage. The row shows only where the display takes Dolby Vision (`AetherPlayer.displaySupportsDolbyVision`: the engine's `displayCapabilities` on tvOS and iOS; on the Mac the engine leaves DV unclaimed, so it always shows). The old `dolbyVisionFEL` toggle becomes Dual Layer on the first read. The tvOS Details pane shows the mode in a "Profile 7 Mode" row for a P7 source. P5 has no engine stills, so its scrub previews come from the server's thumbnails when it has them. Routing lives in the engine's `CodecRoutePolicy.swift`.

## Common Tasks

### Fetching Next Episode

```swift
// Get episodes in current season
let episodes = try await networkManager.getChildren(
    serverURL: serverURL,
    authToken: authToken,
    ratingKey: metadata.parentRatingKey  // Season key
)

// Find next episode
let next = episodes.first(where: { $0.index == currentEpisodeIndex + 1 })
```

### AirPlay and Up Next on iOS and Mac
- `RivuletCore/Playback/AirPlayReceiver.swift` decides when a TV has refused a file (many say nothing, so it watches the clock) and when to switch to a server conversion. Live TV, downloads and split titles have no conversion. `RivuletiOS/Player/IOSExternalScreen.swift` draws the mirrored screen.
- `RivuletCore/Playback/UpNextFlow.swift` holds the card's rules; `IOSUpNextCard` and `MacUpNextCard` only draw it. tvOS has its own flow. In Picture in Picture or the background, the next episode waits for the end of the file.

## Troubleshooting

### Post-Video Not Triggering
- Check if `hasTriggeredPostVideo` flag needs resetting
- Verify credits marker detection in `checkMarkers(at:)`
- Ensure `duration > 60` for time-based trigger (one autoplay countdown before the end; at the end when the countdown is off)

## AetherEngine dependency

- **AetherEngine**: consumed as an **upstream** SwiftPM dependency (`superuser404notfound/AetherEngine`), pinned `exactVersion` (7.87.0), with one optional package trait, `DolbyVisionFelCurves` (P7 FEL curve fold), set in `project.pbxproj`; the other five stay off in every committed build. `Scripts/enthusiast-build.py --fel --height-audio` turns on `DualLayerDolbyVision` + `DolbyVisionStillReshaping` and `TrueHDObjectAudio` + `DTSXObjectAudio` for a self-built copy (#609); the app finds them through `AetherEngine.OptionalComponent` (`AetherPlayer.buildsFEL` / `buildsHeightAudio`) and only then shows the Dual Layer option of the Dolby Vision setting and the Height Speakers row. `restore-package-traits.py` fails CI if any of the five is committed (the fifth, `BitstreamMediaClock`, uses a private API). A bump must keep it: CI's `Scripts/restore-package-traits.py` puts it back after `use-profiles`. **There is no fork** — engine fixes need an upstream release or a host-side workaround; do not propose editing engine sources. Bumping it has a procedure: use the `aether-update` skill. Every bump gets a changelog line. FFmpeg + libdovi arrive **only transitively through Aether**; there is no app-level FFmpeg layer and no direct FFmpegBuild dependency. Since FFmpegBuild 2.0.0 the FFmpeg libs ship as **embedded dynamic frameworks** in `Rivulet.app/Frameworks/` — their `MinimumOSVersion` (26.0) must stay >= `TVOS_DEPLOYMENT_TARGET` (26.0), so do not raise the deployment target.
