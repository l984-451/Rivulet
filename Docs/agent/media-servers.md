# Media providers, photos, folders

### Media providers (Plex, Jellyfin, Emby)

All three backends sit behind one seam, on both apps,
`RivuletCore/MediaProvider/MediaProvider.swift`, with `Plex/`, `Jellyfin/` and `Emby/` below it.
Views talk to the protocol. A non-Plex item plays through `ProviderPlayback+Prepare.swift`,
which never names a backend.

- **One GUI for every server.** No Jellyfin-only or Emby-only surface. A Plex-only feature
  is simply absent on a Jellyfin or Emby item.
- **The upcoming episodes at the end of a show's episode rail are TMDB's, not a server's** (`UpcomingEpisode`,
  RivuletCore/TMDB): the season holding `next_episode_to_air`, dated today or later, minus those the
  server has. They load after the page and are never `MediaItem`s, so nothing can try to play one.
  Settings > Upcoming Episodes (on by default) is checked in `UpcomingEpisode.load`.
- **Never merge across servers, except Continue Watching.** Each server's
  libraries and Home rows show on their own, labelled by server. With more than
  one server signed in, Continue Watching is ONE row (`ContinueWatchingRow`,
  `ContinueWatchingMerge`): the same title on two servers is one card, matched
  on ids only (never title), episodes per show, the copy watched last shown.
  Plex to Plex costs no request (`plex://` guids, `includeGuids=1` on the hub);
  show ids for episodes come from one batched lookup per server, kept forever.
  A card's Mark Watched / Remove reach every copy.
- **The account's other Plex servers (#87) ride the same seam.** The selected
  server keeps `PlexDataStore` and the legacy `.plex` paths; every other server
  on the account is a `PlexProvider` from `PlexExtraServers` (RivuletCore:
  per-profile list and tokens from `/resources`, shared with iOS), shown beside
  Jellyfin by `ServerDataStore`. iOS keys the same servers on
  `PlexMetadata.serverID` / `PlexLibrary.serverID` / `PlexHub.serverID` (nil is
  the selected server) and resolves each through `PlexSession.configuration(serverID:)`.
  `MediaItemRef.isPlex` means the SELECTED server only, so an extra server's
  item takes the provider path; never test `hasPrefix("plex:")` to mean
  "the Plex server".
- **A new feature is a protocol requirement plus one implementation per provider.**
  When a decision point names Jellyfin, generalize it onto the seam.
- Server floor is 10.10 (`JellyfinSession.minimumVersion`), tested on 12.1. No
  per-version code paths.
- **AIOStreams signs in as a Jellyfin server** and puts an `aiostreams` object on each version.
  Its order is the user's own, so `VersionRanking` follows it (`MediaSource.serverRank`) for the
  list and for Play. A version's name is the user's formatter output, several lines long, drawn as
  a title over gray lines (`VersionPicker.rows`). `Placeholder` sources are never files: when
  it doesn't search on open, the one named "Load versions" is an item id whose detail lists the
  versions (`MediaItemDetail.versionLoader`).
- **A Jellyfin or Emby movie split into files (pt1, pt2) plays as one stack** (#789,
  `ProviderPlayback+Stack.swift`), as a Plex stack does. The parts belong to a version, not the
  title (`additionalParts(of:source:)`). The server keeps one position on the first file's length and
  marks the title watched at 90% of it, so reports go through `SplitTitleClock`: true time for the first
  80% of part one, the rest of the title squeezed in after. Use `progressReporter()` and
  `titleTime(_:)`, never the provider's reporter or a raw server offset. A stack never transcodes:
  when a part will not direct play, only the first file plays.
- **Emby is a separate `Emby*` stack beside Jellyfin**, copied and diverged, never
  parameterized: the two share no client, mapper or session. Floor 4.8.11
  (`EmbySession.minimumVersion`), measured on 4.10.2. Sign-in is username and
  password only (no Quick Connect), after an unauthenticated `System/Info/Public`
  probe that must not be Jellyfin. Rules that look wrong until you know them:
  - **Paths are bare and never `/emby`.** Append `Users/{id}/Views` to the typed
    base; never add or strip an `/emby` the user typed. Server-relative URLs it
    returns (`DirectStreamUrl`, `TranscodingUrl`) are joined by concatenation.
  - **The `MediaBrowser` Authorization header only**, with `Token=` on API calls.
    Never `X-Emby-Token`, `Bearer`, or `X-Emby-Authorization`.
  - **Direct-play streams carry `api_key=` in the URL (not `ApiKey`), and images
    carry no token at all**: a bad key turns an image 200 into a 401.
  - **Continue Watching is `Items/Resume?MediaTypes=Video` alone.** No NextUp
    merge: it is already one next-up entry per series.
  - **A user-data POST always carries `Played` and the position ticks together.**
  - **A stream's `Index` equals the container stream index**, sidecars after the
    embedded ones. No Jellyfin-style offset arithmetic.
  - **`ProviderIds` keys are case-insensitive**: one server writes `Imdb` on a
    movie and `IMDB` on a series.
  - **Live TV shows only when `LiveTv/Channels` returns channels.** A free server
    answers every Live TV read with 200 and an empty list, so there is nothing
    else to gate on and no error to raise.
  - The measured facts are in
    `Docs/superpowers/specs/2026-11-04-emby-measured-decisions.md`.

### Photos

A photo library (Plex section type `photo`, Jellyfin `photos`, or `homevideos` holding at least
one photo) is a library like any other: listed in the sidebar and in Settings > Sidebar Libraries, opened by
`PhotoLibraryViewController` (`Views/Photos/UIKit/`), a stack of `PhotoGridViewController` grids
with a focusless full-screen `PhotoViewerViewController` (paging and slideshow, both remote
transports through `DirectionalInputBinding`). Photos are on tvOS, iOS and Mac; the names here are
tvOS's, and the other two are SwiftUI in `RivuletiOS/Photos/` and `RivuletMac/Photos/` over the shared
`RivuletCore/Photos/` listing.

- **Photos are `PhotoItem`, never `MediaItem`.** That is what keeps them out of Home rows,
  Search, the detail page, Continue Watching and Top Shelf. Do not map one into a `MediaItem`.
- **One seam: `PhotoProvider.photoPage(in:folder:query:page:)`**, adopted by extension on the Plex,
  Jellyfin and Emby providers. Every server assumption lives in `PlexPhotoProvider.swift`,
  `JellyfinPhotoProvider.swift` and `EmbyPhotoProvider.swift`.
- **On iOS and Mac, `BrowseStore.libraries` never holds photo libraries (`photoLibraries` does),**
  which is what keeps photos off Home.
- **`visibleSidebarLibraries` lists photo libraries; `visibleMediaLibraries` does not.** The
  second feeds Home rows, hub fetches and prefetch, so widening it puts photo sections on Home.
- **Never request the original file.** Thumbnails ask the photo transcoder for a 520 px cover,
  the viewer for a fit inside 3840x2160 with no `minSize` (`minSize=1` scales to cover, so a
  portrait photo comes back larger than the screen). The transcoder applies EXIF rotation.
- **Both servers are measured (PMS 1.43.4, Jellyfin 12.1).** What Plex does:
  - An album, a photo and a clip all sit under `Metadata`. An album is `type="photo"` with a key
    ending in `/children` and carries no item count; a clip is `type="clip"`.
  - Every level is two `/library/sections/<id>/all` requests: `type=14` for its albums and
    `type=13,12` for its photos and clips, both with `parent=<album>` inside a folder. Do not
    page `/library/metadata/<album>/children`: sorted by date it puts sub-albums last.
  - At the root `type=13,12` lists only the photos loose in the root folder.
    `clusterZoomLevel=1` makes it every photo and clip in the section, sorted and paged.
  - `originallyAvailableAt` is a camera-local day: parse it in the device's zone, or the caption
    is a day early west of UTC. `addedAt` is the file's date, not the scan time.
  - HEIC files were not indexed on the test server (0 of 4): they are absent from every listing.
  - A clip's Part is the video file (the transcoder answers 500 for it): its still is the thumb.
- **What Jellyfin does:**
  - **A `homevideos` view is a photo library only when it holds a photo.** `JellyfinProvider.libraries()`
    asks each one for a count (`holdsPhotos`: `Items?parentId=<view>&recursive=true&includeItemTypes=Photo&limit=0`,
    48 bytes). None leaves it `.mixed`: the video page and its Home row, as before the photo
    feature. A failed probe fails `libraries()`, so the store keeps the previous list. A `photos` view is always a photo library, with no probe. A 12.1
    server can only create `homevideos`. The mapper stays pure (`homeVideosHoldPhotos:`).
  - Every level is two `Items` requests with `parentId`: `includeItemTypes=PhotoAlbum,Folder`
    sorted by `SortName`, first page only, and `includeItemTypes=Photo,Video` sorted
    `DateCreated,SortName` descending and paged against `TotalRecordCount`. The media request
    adds `recursive=true` at the root, which lists every photo and clip in the library.
  - **The folders request must say `recursive=false`.** With `includeItemTypes` and a library id
    the server recurses by itself: the root gains every nested album and the library's own
    physical `Folder`. Inside an album it does not.
  - A sub-folder is a `PhotoAlbum`. `RecursiveItemCount` counts its photos and clips at any
    depth. It has no image (404), so the cell keeps the folder glyph.
  - A photo's `PremiereDate` is the camera's wall clock stamped `Z`: read its first ten
    characters as a day in the device's zone. A clip's `PremiereDate`, and `DateCreated` (all a
    photo without EXIF has), are real instants. `DateCreated` arrives only with `fields=DateCreated`.
  - Images come from `Items/<id>/Images/Primary` with the item's tag and no token:
    `fillWidth=fillHeight=520` is a cover, `maxWidth=3840&maxHeight=2160` a fit. Neither
    upscales, both apply EXIF rotation. No size parameters means a full-resolution re-encode.
  - Server limits: HEIC is not indexed (0 of 4), `isFolder` is not an `/Items` parameter, and
    the legacy `X-Emby-Token` header answers 401 (the client sends `Authorization: MediaBrowser`).

### Folders

A video library can be browsed as it sits on disk, on all three apps. `MediaLibrary.offersFolders(on:)`
decides where (any Plex movie or TV library, and every library that `browsesByFolder`); `FolderListing`
in `RivuletCore/Folders/` is the one listing. A library with no metadata opens on Folders but always keeps
its title grid and sort one pick away: folders-only (the 10-19 design) hid sorting from large libraries.
