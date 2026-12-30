# Watch Together

### Watch Together (#494)

Everyone streams their own copy; a relay holds the shared timeline. Built on the
[Open Watch Party](https://github.com/edde746/openwatchparty) Swift SDK (Apache-2.0,
pinned `exactVersion`), the protocol Plezy moved to. Only the `WatchTogether` files
import it. All three apps: `WatchTogetherSession`, `WatchTogetherPlayerAdapter` and
`WatchTogetherResolver` (finds copies on every server, describes the playing title) are
shared. `WatchTogetherClient` (RivuletCore) runs the room for iOS and Mac over
`PlaybackStart`; `IOSWatchTogether` and `MacWatchTogether` add the player hooks, alerts and
views. tvOS has its own `WatchTogetherCoordinator` over `UniversalPlayerViewModel`.
Hosting is the player's Watch Together button on every app; joining is the sidebar row
(tvOS), the Account sheet (iOS) and File > Join Watch Together (Mac).

- **Rooms run on Open Watch Party's public relays** (`Relays.public()`, one shared
  instance), so they are shared with every OWP app, Plezy included. The relays are free
  only for OSI-licensed apps; Rivulet has the operator's written permission (2026-11).
  Debug reads `RIVULET_OWP_RELAY` to point at a local `owp-relay` for tests.
- **Presses go to the room, never the player.** `requestPlay` / `requestPause` /
  `performSeek` hand them to the party, and the SDK drives the player through the
  adapter's `sync*` calls when the relay answers. A new control that touches the player
  directly splits this device from the room.
- **Rooms start paused**, so everyone can load before anyone presses play. `pause()` is
  sent once the relay confirms the media (`holdsNextMedia`): before that the room
  answers `invalid_message`. Control is `.everyone`; the relay's default is host only.
- **The trim holds drift under about 40 ms.** The SDK ignores anything under 350 ms, and
  the engine starts about 310 ms late (simulator), so two devices could rest 700 ms
  apart. `WatchTogetherPlayerAdapter.trimRate` nudges 2% in that gap and stands aside
  for the SDK's own 4% nudge.
- **The host decides what follows.** `blocksLocalAdvance` stops a guest's Up Next; a
  guest parks on the last frame until the host's `setMedia` re-presents its player.
- **Copies are found by `TitleCopies`** (`RivuletCore/MediaProvider/`), the same matcher
  the detail page's Versions lists from (#466): the plex:// guid on Plex, else a title
  search that `sameTitle` confirms, an episode through its show. Fix matching there once.
- **A resolver has 30 s in total**, so servers are asked at once with 12 s each
  (`within`). `/library/all?guid=` matches `plex://` guids across sections but NOT
  `imdb://` or `tmdb://`, and rounds durations (6480000 for 6455934, PMS 1.43.5): take
  durations from full metadata.
- **Test with `owp-peer`** from the Open Watch Party repo against a local `owp-relay`:
  `RIVULET_WT_HOST=1` or `RIVULET_WT_JOIN=<code>` log drift each second. Its `sleep` is
  in milliseconds. Use a demo or test library: playback writes to the real server.
