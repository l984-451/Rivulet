# Seerr requests

Request missing movies and shows through a Seerr server, on all three apps and for every server
type (Seerr tracks Plex, Jellyfin and Emby libraries). Settings > Servers > Seerr (iOS: Account
sheet, Mac: Settings > Account).

Shared code is in `RivuletCore/Seerr/`: `SeerrClient` (the REST calls), `SeerrModels` (states and
their rules), `SeerrCatalog` (on/off, search, More Like This, the quality cache), `SeerrRequestModel`
(one title's state and requests, for all three apps) and `SeerrSettings`.

## Sign-in

- **Every profile has its own sign-in** (`SeerrProfile`). `primary` is the account the app is signed
  in with: the Plex account, else the user the Jellyfin or Emby server was signed in with. Any other
  Plex Home profile or server user has its own Keychain item and its own iCloud entry
  (`seerr:plex_<id>`). `SeerrSettings.saved` and `revision` follow the profile by themselves; a new
  way to switch profiles must call `SeerrSettings.profileChanged()` so the screens reload.
- Another profile is offered the household's address, never its credential.
- Signing out of a media server forgets its profiles' sign-ins; after the last server, all of them. That
  is always for this device only, also when another device caused it, so iCloud doesn't bring them back.
- **A credential is saved only after Seerr accepted it** (`checkAndSave`, or the sign-in itself), so a
  mistyped key never replaces a good one here or in iCloud.
- iCloud: `SyncedAccountKind.seerr` updates in place, but only for the same server and Seerr user
  (`syncIdentity`), so a renewed session reaches the other devices.
- An address without a scheme is http on the local network and https elsewhere (`apiBase`).
  Redirects are refused, because they could carry a password or key to another host.
- Restricted profiles get neither the Request row nor the button.

## Requests

- **HD and 4K are separate** (`SeerrStatus`): Seerr tracks and requests them apart, so one never
  blocks the other. Only the search badge combines them.
- **Seerr's default quality is sent without a server or profile.** A profile named by an admin beats
  Seerr's override rules and its anime profile.
- `SeerrUser` reads the permission bits from `auth/me`: only Manage or Advanced Requests may pick a
  profile (Seerr ignores it from anyone else), and HD and 4K each need their own right (else 403).
- `MediaStatus` follows Seerr's server code, not its published spec: 6 is Blocklisted, 7 Deleted.
- A reply that arrives after the server or profile changed is dropped (`SeerrSettings.revision`).
- Seerr answers 403, not 401, to an API key it doesn't know.

## Detail pages of titles not in the library

`DiscoverDetailSource` wraps the TMDB source under the same id. `itemDetail` is TMDB's own answer and
never waits; `fullDetails` asks TMDB, Plex Discover and Seerr at once and gives the detail again after
each answer (Plex's is preferred). `CatalogTitlePage.updates` adds More Like This and is what every
app's page reads: **each row shows when its own source answers; never make one wait for another.**
Don't call `fullDetails` for a list of titles (the Watchlist carousel resolves 25 at once).

On tvOS the rows go through `BelowFoldCollectionView.show(partial:)`, which leaves the row in use alone
and keeps it in place when rows arrive above it.

Trailers come from Seerr only (a YouTube id). Plex Discover lists its own under
`/library/metadata/<key>/extras` as plain MP4 links, which no app's trailer player takes yet.

Discover sends `librarySectionID` and tag ids as strings, which `PlexMediaContainer` and `PlexTag`
read leniently. iOS and Mac load such a title in `loadCatalogTitle`; tvOS in
`MediaDetailChromeView.loadFullCatalogDetail` (the top) and `MetadataOnlyBelowFold` (the rows).
