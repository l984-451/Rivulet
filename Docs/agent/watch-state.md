# Watch state and progress reporting

### Watch State

`WatchProgressPolicy` is the **only** definition of "has a resume point" and
"how far in" (2% floor, 90% ceiling, one capped fraction). `MediaUserState`,
`MediaItem`, and `PlexMetadata` all delegate to it — there were once three rival
copies under the same name, two of them gating the same resume prompt with
different thresholds. Do not add a fourth: extend the policy.

Two rules that look wrong until you know them:
- **A resume point outranks the watched flag.** `PlexMetadata.isWatched` reports
  false while a rewatch is in progress, and the poster/episode cells draw the
  progress bar *instead of* the watched glyph. A label keyed on
  `viewOffset > 0 && !isWatched` mislabels a resumable rewatch (issue #270).
  `MediaUserState.isInProgress` adds `!isPlayed` for exactly one reason: On Deck
  must advance past a finished episode.
- **Drawing a partial progress bar is a different rule** (`0 < fraction < 1`) and
  lives at the render sites on purpose. Folding it into the 90% ceiling changes
  every tile.

**When a player reports is `PlaybackTimeline`** (`RivuletCore/Playback/`), used by all
three apps for every server: it opens with `playing`, reports each 10 s, repeats `paused`,
and goes quiet once stopped or ended by the server, until the next item. Players feed it
transport changes and ticks and supply the send; do not put a timing rule in a player.

**Changing watch state must repaint.** `.plexDataNeedsRefresh` is the live
channel; all three UIKit surfaces observe it. Post it after the server call.
The old optimistic path (`PlexDataStore.updateItemWatchStatus`,
`.episodeWatchedStatusChanged`) is deleted; don't revive it.

**A Continue Watching card is hidden ahead of the server only when nothing follows
it** (`WatchStateRouting.leavesNoSuccessor`): Remove, and Mark as Watched on anything
but an episode. tvOS hides with a batch delete
(`PlexHomeViewController.hideFromContinueWatching`; a crossfade reload under focus is
what `90bfd2b` reverted), iOS and Mac in `BrowseStore`. The hide lifts after the
refetch, so a card the server kept comes back. An episode's card waits for the
server and becomes the next episode in one change. Never guess a successor or
rewrite the row from the player's position.

**The server counts a finished play itself.** PMS marks a title watched, clears its
resume point and adds a play once a timeline passes its played threshold or first
credits marker (measured on 1.43; a position under about a minute is never stored).
A scrobble on top counts the play again: one viewing of an episode read as 3 plays.
So each player asks first (`PlexNetworkManager.serverCountedPlay`, with the view count
from when playback began) and scrobbles only when the server has not. After a scrobble,
a `playing` report below the server's completion point brings the resume point back,
which is why leaving at or after the credits mark also marks watched (`watchedMark`).

Home answers the notification with Continue Watching and the promoted rows
(`PlexDataStore.refreshAfterWatchStateChange`). The global `/hubs` (about 500 KB,
over a second on the server) is fetched once a session for the hero's fallback, and
each library's own hubs are refreshed by that library's page. A library or
drill-in page that is off screen defers its refresh to `viewDidAppear`
(`needsWatchStateRefresh`).

**Continue Watching is fetched alone, and nothing sits between that fetch and the
repaint.** `PlexDataStore.pollContinueWatching` (the selected Plex server, plus
`ServerDataStore.refreshContinueWatching` for the others) runs every 30 s, at 2, 5,
13 and 28 s after playback, when the player starts to close, and when the sidebar
opens, a detail page closes, Home appears or the app comes forward (one fetch per
10 s for those). Polling is off while a player is open, and the TV button leaves it open, so
`refreshTopShelfBehindPlayer` fetches once on the way to the background or Top Shelf stays
as it was before that title. iOS and Mac: `BrowseStore.refreshContinueWatching`. Project Home
before Top Shelf and never await `TopShelfFeed.refresh()` in a fetch: it composes up
to ten cards with artwork downloads and a Vision pass each, and the row used to wait
on that. These fetches overlap, and `AnswerOrder` (RivuletCore) decides which answer
stands in all three stores: the row asked for last, whichever answers last. Do not
drop an answer because a newer fetch has begun (it may never answer), and do not await
another server's row from the selected server's path (one that is down holds it).
