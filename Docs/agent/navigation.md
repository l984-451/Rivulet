# Sidebar, profiles, Top Shelf, deep links

### Sidebar and profiles

**The sidebar is custom, and its reference is the Apple TV app's sidebar.** The
Apple TV app does not use UIKit's system tab sidebar: it builds its own on a
split view, with its own panel radius, row pitch, focus platter and icon column.
`ShellSidebarViewController`'s `Metrics` are measured against that. Do not
measure the system sidebar (`UITabBarController`, `TabView(.sidebarAdaptable)`)
as the reference: its numbers differ (a 52 pt panel radius against the Apple TV
app's 40), and matching it moves Rivulet away from the app it sits beside. Only
the panel frame, the pill origin and the morph timing still come from the system
sidebar.

- **`RootShellViewController` is the shell**: one content child per tab, the
  sidebar as chrome, the left-edge focus catcher and the Menu policy. SwiftUI
  stays the tab authority. The shell reports intent through `onTabChange`, and
  `TVSidebarView`'s selection binding pushes the result back. The rows come from
  `ShellSidebarModel.sections`, which is pure and unit-tested.
- **The profile row is not a tab.** Selecting `.account` never becomes
  `selectedTab`: with more than one profile it presents `ProfileSwitcherPopup`
  (the profile panel), and while that is up the collapsed pill names the user.
  Closing the panel on the profile it opened on reopens the sidebar on the
  profile row (`profileRowRequest`). Switching to another profile goes to Home
  with the sidebar closed (`collapseRequest`), as the Apple TV app does.
- **Live TV with no media server opens on Live TV.** With no Plex, Jellyfin or Emby
  signed in, `ShellSidebarModel` hides Search, Home, Discover and Watchlist
  (`opensToLiveTV`) and `TVSidebarView` switches to the Live TV tab.
- **A new install sees the setup landing instead of the shell.**
  `SetupLandingViewController` (cards for Plex, Jellyfin, Emby and Live TV on
  `WelcomeGlowView`, maps from `tools/welcome/flow_map.py`) stands in until Start
  Watching sets `setupComplete`; signing out of everything clears it. Its flows
  are the Settings pages themselves, run standalone
  (`SettingsContainerViewController(rootPage:)` + `onExit`): never a second form.
- **Apple TV users: one Rivulet, a profile each** (`AppleTVUsers`, `HouseholdDefaults`).
  The app runs as each Apple TV user (`runs-as-current-user-with-user-independent-keychain`),
  which splits UserDefaults and the Keychain per user. `HouseholdDefaults` mirrors the
  defaults domain into one shared Keychain item and restores it first thing in
  `RivuletApp.init`, and `KeychainHelper`'s default scope is the shared Keychain, so
  servers, sign-ins and settings stay shared. Only `HouseholdDefaults.profileKeys` and the
  profile Keychain items stay per Apple TV user, while Match Apple TV User is on. A new
  per-person key joins that list, or it is shared. iCloud sync's keys and App Attest are
  always per user. A reinstall keeps the setup: the shared copy survives it.
- **"Profile Picker on Launch" is a hard gate.** `ProfilePickerOverlay` reports a
  chosen profile through `onSelected`; `TVSidebarView` re-presents the picker on
  any other close, so Menu cannot dismiss it into the last profile's content.
  Content, What's New and a held deep link (`DeepLinkHandler.isShellReady`) all
  wait behind it. The same gate comes up mid-session when
  `needsProfileSelection` turns true, and it stops music and dismisses whatever
  is presented first, because the picker cannot present over a player.

### Top Shelf and deep links

**URL and user-activity entry points live on the SwiftUI scene and must stay
there**: `.onOpenURL` and `.onContinueUserActivity` on the `WindowGroup` in
`RivuletApp.swift`. In a scene-based app UIKit never calls the app delegate's
`application(_:open:options:)`, and it fails silently. Rivulet handled links
there for six months, and for that whole time every Top Shelf button opened the
app and did nothing else.

- **One link definition**: `RivuletCore/Links/RivuletLink.swift` builds and parses
  `rivulet://play` and `rivulet://detail`, and is compiled into the app and the
  Top Shelf extension. Do not write the scheme, a host or a query name as a
  string anywhere else.
- **Title links name a title by public id, not a server item** (iOS and Mac; tvOS
  ignores them): `rivulet://detail|play?tmdb=<id>&type=movie|show` or
  `imdb=tt<digits>` (`type` optional), with `season=`/`episode=` and
  `server=<provider id>`. When more than one server has the title the app asks
  which; a second copy on the same server opens the first.
- iOS and Mac resolve every link with `RivuletLinkResolver.resolve` (`IOSLinkHost`,
  `MacRootView`); tvOS uses `DeepLinkHandler`.
- `DeepLinkHandler` holds a link that arrives before the shell is ready
  (`isShellReady`: launch, the profile gate) and delivers it afterwards.
- **Verify any change by opening a link**, with the app closed and with it
  running. A clean build says nothing about whether the scene receives the URL.

```bash
xcrun simctl openurl <udid> "rivulet://detail?ratingKey=<key>"
xcrun simctl openurl <udid> "rivulet://play?ratingKey=<key>"
xcrun simctl openurl <udid> "rivulet://detail?tmdb=603&type=movie"   # iOS
```
