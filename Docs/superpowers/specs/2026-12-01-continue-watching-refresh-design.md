# Continue Watching Refresh

Date: 2026-12-01. Status: approved.

## Why

The Continue Watching row on Home is sometimes seconds behind the server. The
user sees the old row after marking a title watched, after leaving the player,
and on the way back from a detail page or another library, and then watches it
change.

## Causes

Read from the code. None of the delays were timed, because the test servers
were unreachable while this was written.

1. **Home's row waits on Top Shelf.** `PlexDataStore.fetchContinueWatchingOnly`
   and `fetchHubsFromServer` store the new hub, then await
   `TopShelfFeed.refresh()`, then call `projectHomeItems()`. Home draws from the
   projection. Top Shelf builds up to ten cards (`TopShelfFeed.limit`) one after
   another, and a card with no file on disk costs a metadata read, two full-size
   image downloads and a Vision pass. A title new to the row takes that path,
   which is why the delay comes and goes.
2. **The refresh after playback is held for 2 s.** `plexPlaybackRefresh` sleeps
   2 s after the stop report before it posts `.plexDataNeedsRefresh`, and the
   stop report itself is sent after the player has closed.
3. **Mark as Watched waits for the server**, then refetches, then crossfades.
   Remove is optimistic for the selected Plex server on tvOS only.
4. **Other servers on tvOS have no poll.** `ServerDataStore.load` publishes a
   server's Continue Watching only after its libraries and every Recently Added
   row have also loaded.
5. **iOS and Mac rerun the whole Home feed** on a watch-state change
   (`BrowseStore.watchStateDidChange`), and have no poll.

## Goals

1. Home's row repaints as soon as a Continue Watching fetch returns.
2. Mark as Watched on a movie hides its card at once, as Remove does. Mark as
   Watched on an episode makes one crossfade to the server's row, so the card
   becomes the next episode in a single change.
3. Remove hides the card at once on every server type and every app that
   offers it.
4. The row is current when Home is shown again after the player, a detail page
   or another tab.
5. Every server's Continue Watching is polled every 30 s on all three apps,
   paused during playback and in the background.

## Non-goals

- Rewriting the row locally from the player's last position.
- Guessing an episode's successor locally.
- Sending the stop report earlier in the player's exit.
- Adding Remove from Continue Watching to iOS, which does not offer it today.

## Approaches

**Picked: fetch earlier and stop waiting.** Every change still comes from the
server. The work is removing waits (Top Shelf, the 2 s hold, the full Home
reload) and starting fetches sooner (the player closing, the sidebar opening).
The only local change is hiding a card whose title has no successor.

**Rejected: a local projection of the row.** The client would move the played
title to the front, set its position, and swap a finished episode for the next.
That means copying server rules for which episode follows and when a title
counts as watched. A wrong guess shows two changes in a row, which is the
behavior the user asked to remove. Optimistic watch-state mutation was removed
once before for the same reason.

**Rejected: moving the final report to the start of the player's exit.** It
would give the exact position about 0.4 to 0.8 s sooner (the exit fade plus the
dismissal, an estimate). It reorders stop, watched and transcode teardown in
`UniversalPlayerViewModel`, which has broken before (#585, #605).

## Design

### tvOS, selected Plex server (`PlexDataStore`)

- `fetchContinueWatchingOnly` and `fetchHubsFromServer` project first. The Top
  Shelf refresh starts after the projection and is no longer awaited by the
  fetch. `TopShelfComposer` already runs one composite at a time.
- Overlapping fetches are ordered by `AnswerOrder` (`RivuletCore/MediaProvider/`),
  which all three stores share. The row asked for last stands, whichever fetch
  answers last. An answer is still taken while a newer question is out, because
  that question may never be answered.
- `plexPlaybackRefresh` posts with no sleep. The post-playback rechecks become
  2, 5, 13 and 28 s after the player closes, so a server that is slow to show
  the stop report is no worse off than today.
- `refreshContinueWatchingBeforeReturn()` fetches while playback is still
  marked active. `PlayerContainerViewController.fadeOutThenDismiss` calls it.
  The server has the position to within one 10 s timeline tick by then, and has
  already counted a finished play.
- `pollContinueWatching` also starts the other servers' refresh, so the timer,
  the rechecks, the foreground return and every trigger below reach them. It
  does not wait on them: a server that is down must not hold the selected
  server's row. The timers start when any server is signed in.

### tvOS, other servers (`ServerDataStore`)

- `refreshContinueWatching()` fetches each loaded server's row alone and
  publishes each answer as it arrives.
- `.plexDataNeedsRefresh` runs that first and the full `reload()` beside it.
- A full load that began before a row was fetched alone keeps the newer row.

### tvOS, Home (`PlexHomeViewController`)

- One handler serves both Continue Watching menu actions on every server type,
  through the provider seam, and reaches every copy of a merged card.
- Remove, and Mark as Watched on anything but an episode, hide the card with
  the existing batch delete (`pendingCWRemovals`, `pendingShelfRemoval`). The
  server call and refetch run behind it. A refusal brings the card back.
- Mark as Watched on an episode keeps the card and posts
  `.plexDataNeedsRefresh` after the server call, as today.
- Remove posts `.plexDataNeedsRefresh` when a copy sits on a Jellyfin, Emby or
  extra Plex server. Remove clears the resume point there, and that server's
  own pages draw it.
- A row whose only card is hidden leaves with it.
- `pendingCWRemovals` holds `MediaItemRef`, so two servers with the same item
  id cannot hide each other's cards.

### tvOS, triggers

Each calls `refreshContinueWatchingIfStale()`, which skips a fetch made in the
last 10 s.

| Trigger | Site |
|---|---|
| The sidebar opens | `RootShellViewController.expandSidebar` |
| A detail page starts to close | `PreviewCarouselViewController.performDismissMorph`, the episode page's dismissal |
| Home appears | exists (`refreshOnReappearIfNeeded`) |
| The app returns to the foreground | exists (`refreshOnForegroundReturn`) |
| The player closes | exists (`onDismiss`), plus the fetch at the start of the exit |

### iOS and Mac (`RivuletCore`)

- `HomeFeedLoader.refreshContinueWatching(_:)` refetches each loaded server's
  row alone and publishes each answer as it arrives. `AnswerOrder` orders it
  against a full load. A server whose last load failed is not asked.
- `BrowseStore.refreshContinueWatching()` wraps it, and
  `refreshContinueWatchingIfStale()` adds the 10 s throttle.
- `watchStateDidChange()` starts the Continue Watching refresh beside the full
  refresh and does not wait on it.
- `setWatched(true, for:)` on a title that is no episode, and
  `removeFromContinueWatching`, hide the card before the server call. The hide
  lifts once the card's own servers have answered for their rows, or at once
  when the server refuses.
- A 30 s poll runs in `BrowseStore` while the app is in the foreground
  (`HostPlatform.isForeground`) and no video is playing
  (`.plexPlaybackStarted` and `.plexPlaybackStopped`).
- Triggers: `.plexPlaybackStopped` (the player closing),
  `HostPlatform.willEnterForeground`, and the Home view appearing on each app.

### CLAUDE.md

The Watch State section says optimistic Continue Watching mutation from a shelf
must stay out. Commit `4a1e682` brought it back with a batch delete. The line is
replaced with the rule above: a card with no successor may be hidden at once,
and nothing else is guessed.

## Testing

Unit tests, with `StubMediaProvider`:

- `AnswerOrder` refuses an older question's answer and takes an answer while a
  newer question is still out.
- `HomeFeedLoader.refreshContinueWatching` replaces one server's row, keeps the
  rest of its answer, and is dropped when a full load starts during it.
- `ServerDataStore.refreshContinueWatching` replaces the row and keeps the
  Recently Added rows. A full load begun earlier keeps the newer row.
- `WatchStateRouting.leavesNoSuccessor` is false only for an episode.

`PlexDataStore`, `BrowseStore` and the Home view controller have no test harness,
so the Top Shelf ordering and the hide itself are checked by reading, in the
simulator, and on a device.

All three apps are built locally, since `RivuletCore` changes.

## Device Checks

The simulator cannot settle these.

- Focus after Mark as Watched hides a movie's card in a row of several, and in
  a row of one.
- The row on return from the player on a real Apple TV with Match Content on,
  after a partial play and after a finished episode.
- Launch on a 3-core Apple TV, since Top Shelf now composes while Home loads
  its first images.
- A Continue Watching change that arrives while a detail page's cards fly back
  to their tiles.

## Risks

- Top Shelf used to finish before Home's rows were projected at launch. It now
  runs beside Home's first image loads. It composes one card at a time at
  utility priority.
- The fetch at the start of the player's exit can show a position up to 10 s
  old until the stop report is answered. The row then updates once more.
