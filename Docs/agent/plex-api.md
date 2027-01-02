# Plex API and metadata

### Plex Metadata Hierarchy

For TV shows:
- **Show** (`grandparentRatingKey`) → **Season** (`parentRatingKey`) → **Episode** (`ratingKey`)
- Episode has `index` (episode number) and `parentIndex` (season number)

**Note**: Items from "Continue Watching" hub may lack parent metadata. Use `PlexNetworkManager.getMetadata()` to fetch full details.

## Plex Discover API

The Plex Discover API uses three different hosts:
- `discover.provider.plex.tv` — watchlist CRUD (`/library/sections/watchlist/all`, `/actions/addToWatchlist`, `/actions/removeFromWatchlist`)
- `metadata.provider.plex.tv` — metadata matches (`/library/metadata/matches?type={1|2}&guid=tmdb://X`)
- `metadata-static.plex.tv` — image CDN (fully-qualified URLs, no auth needed)

| Requirement | Notes |
|------------|-------|
| Token | Must use `authToken` (account-level), NOT `selectedServerToken` |
| GUIDs | Pass `includeGuids=1` — Plex omits the `Guid` array by default |
| Pagination | `X-Plex-Container-Size` is rejected on the watchlist endpoint |
| Mutations | Resolve external GUID → discover `ratingKey` via matches endpoint first, then PUT actions |

## Plex server API gotchas

**`getFullMetadata`, `getChildren` and `getAllLeaves` share a read for 10 seconds**
(`RecentReads` in `PlexNetworkManager`), because a detail page asks for one title from
several places at once and Play asks again. Every write in `PlexNetworkManager` calls
`forgetRecentReads()` on its way out; so do `PlexProgressReporter`, the tvOS
`.plexDataNeedsRefresh` observer in `PlexDataStore`, and `BrowseStore.watchStateDidChange`.
A new write endpoint, or a write that goes around the manager, must call it too, or the
page that repaints after the write shows the old state.

**Search through `/hubs/search`, never the legacy `/search`.** Measured on PMS 1.43.5:
`/search` caps each type at 15, so "christmas" returned 15 home videos and no film from
the Movies library. `/hubs/search` caps per hub (`limit`), scores each result, and adds
actor, director, genre and collection hubs (`PlexHubSearch`). An item with `reason=actor`
or `director` matched a person, not its title, and episodes of a matching show come back
too, so the title rows filter both.

**Never send `directPlay=1` to `start.m3u8`.** PMS decides on direct play, then refuses the
transcode session with 400 (measured on 1.43.5). `directPlay=0&directStream=1` copies the
video, Dolby Vision included, after a `/decision` with the same parameters.

**Music rows** (measured on 1.43.6). `/hubs/sections/{id}` sends mixes and stations only with `includeMyMixes=1` and
`includeStations=1`. Neither has a ratingKey. A mix's `key` is a section filter: add `type=10` for its songs, which come grouped by artist.
A station plays through `POST /playQueues?type=audio&uri=server://{machineID}/com.plexapp.plugins.library{key}`, which answers
21 songs whatever `window` says; `GET /playQueues/{id}?window=200` answers the rest. `/library/all/top?type=9&librarySectionID=`
counts plays between `viewedAt>=` and `viewedAt<=`; an owner's token counts every user's without `accountID=1`.

**Hub items are not full metadata.** `/hubs/continueWatching` sends the `Guid`
array only with `includeGuids=1` (which `continueWatchingURL` sends), and only three `Role` entries. Anything keyed on external
ids or the full cast reads `getFullMetadata` first, as Insights does
(`insightsFullMetadata`).

**`X-Plex-Container-Size` is ignored unless `X-Plex-Container-Start` is sent
with it.** Measured on PMS 1.43.4: `/library/recentlyAdded?X-Plex-Container-Size=1`
returned all 50 items (75KB); adding `X-Plex-Container-Start=0` returned one
(1.7KB). So a `limit:` argument that only sets the size parameter silently does
nothing, and the caller pays for the full page. `getRecentlyAdded` has shipped
that way, which is why its `start` is an optional parameter rather than always 0:
`PlexProvider.recentlyAdded` was tuned against the over-fetch, so making the
limit work would shrink its results.

**Neither `updatedAt` nor `scannedAt` on `/library/sections` detects new content.**
On the same server a section's `updatedAt` was six months stale with items added
that morning (it tracks section settings, not contents), and `scannedAt` moved on
every library at once from the scheduled scan whether or not anything was added.
The working signal is the newest item on `/library/recentlyAdded` capped with
`X-Plex-Container-Start=0&X-Plex-Container-Size=1`, keyed on ratingKey + addedAt +
`updatedAt` together, because an episode added to the season that is already
newest keeps that season's ratingKey and moves only its timestamps. `PlexDataStore`'s 30s poll
uses exactly this to decide when to refetch Home's Recently Added rows (#315).
