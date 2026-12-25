# Continue Watching Refresh Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Continue Watching row is current when Home is shown, and a watched movie's card leaves at once.

**Architecture:** Every change still comes from the server. The work removes waits between a fetch and the repaint, adds a Continue Watching-only fetch where only a full Home reload existed, and starts fetches earlier. One local change: a card whose title has no successor is hidden ahead of the server.

**Tech Stack:** Swift 6, UIKit (tvOS), SwiftUI (iOS, Mac), XCTest.

**Spec:** `Docs/superpowers/specs/2026-12-01-continue-watching-refresh-design.md`

## Global Constraints

- No `#if os(...)` under `RivuletCore/`.
- Server calls go through the provider seam (`MediaProviderRegistry.shared.provider(for:)`).
- Poll interval 30 s. Trigger throttle 10 s. Post-playback rechecks at 2, 5, 13 and 28 s.
- One commit at the end, after all three apps build and the tests pass. No push.
- New comments are one or two lines.

## Review Focus

1. Two removals in quick succession: each card's hide lifts on its own refetch, and the first lift does not bring the second card back.
2. The server refuses a write: the card returns after the refetch.
3. Two Continue Watching fetches overlap and the older answers last: the older answer is dropped.
4. A profile or server user changes during a Continue Watching-only fetch: its answer is dropped.
5. Hiding the only card in the row: the row leaves and focus moves to a neighbor (device check, no unit test).

---

### Task 1: Other Servers' Continue Watching Alone (tvOS)

**Files:**
- Modify: `Rivulet/Services/MediaProvider/ServerDataStore.swift`
- Test: `RivuletTests/Unit/ServerDataStoreTests.swift`

**Interfaces:**
- Produces: `func refreshContinueWatching() async` on `ServerDataStore`.

- [ ] **Step 1: Write the failing tests**

```swift
func test_refreshContinueWatching_replacesTheRowAndKeepsRecentlyAdded() async
// load with CW [a] and one Recently Added row; set continueWatchingItems = [b]; refresh.
// XCTAssertEqual(cwRow.items.map(\.ref.itemID), ["b"]); the Recently Added row is still there.

func test_refreshContinueWatching_anEmptyAnswerDropsTheRow() async
// continueWatchingItems = []; refresh. XCTAssertFalse(store.homeRows.contains(where: \.isContinueWatching))

func test_refreshContinueWatching_aFailedFetchKeepsTheRow() async
// continueWatchingError = URLError(.timedOut); refresh. The row still holds [a].

func test_load_begunBeforeARowWasFetchedAloneKeepsTheNewerRow() async
// Hold the full load on the stub's hubs gate with CW [a]; set [b]; refresh; release the gate.
// The row holds [b].
```

- [ ] **Step 2: Run them, expect failure** (`refreshContinueWatching` is undefined)

Run: `xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' -only-testing:RivuletTests/ServerDataStoreTests`

- [ ] **Step 3: Implement**

`refreshContinueWatching()` asks each provider in `MediaProviderRegistry.shared.secondaryProviders` that has a slice for the same user (`sliceUsers`), at once, for `continueWatching(limit: 20)`. A nil answer keeps the row. It stamps `continueWatchingAt[providerID]`, replaces the slice's Continue Watching row, and calls `publish()` once when any row changed. The user is checked again after the fetch. `load(from:)` notes its start time and keeps the slice's row when the stamp is later. The `.plexDataNeedsRefresh` observer starts `refreshContinueWatching()` in a `Task` and then calls `reload()`.

- [ ] **Step 4: Run the tests, expect pass**

### Task 2: Selected Plex Server and the Player (tvOS)

**Files:**
- Modify: `Rivulet/Services/Plex/PlexDataStore.swift`
- Modify: `Rivulet/Views/Player/UniversalPlayerViewModel.swift` (`plexPlaybackRefresh`)
- Modify: `Rivulet/Views/Player/PlayerContainerViewController.swift` (`fadeOutThenDismiss`)

**Interfaces:**
- Consumes: `ServerDataStore.refreshContinueWatching()`.
- Produces: `func refreshContinueWatchingBeforeReturn() async` on `PlexDataStore`. `refreshContinueWatchingIfStale(olderThan:)` keeps its signature and now reaches every server.

- [ ] **Step 1: Project before Top Shelf.** In `fetchContinueWatchingOnly`, `fetchHubsFromServer` and `refreshAfterWatchStateChange`, `projectHomeItems()` runs before Top Shelf, and Top Shelf starts in an unawaited `Task` (`private func refreshTopShelf()`).
- [ ] **Step 2: Drop a superseded fetch.** `fetchContinueWatchingOnly` counts its starts in `continueWatchingFetchGeneration` and returns without applying when a newer fetch has started.
- [ ] **Step 3: Reach the other servers.** `pollContinueWatching()` runs `ServerDataStore.shared.refreshContinueWatching()` beside the Plex fetch and no longer returns early without Plex credentials. `startPollingIfNeeded()` starts the timers when `authManager.selectedServerURL != nil || ServerDataStore.shared.isSignedIn`.
- [ ] **Step 4: Rechecks.** `schedulePostPlaybackRefreshBurst` sleeps `[2, 3, 8, 15]`.
- [ ] **Step 5: The fetch before return.** `refreshContinueWatchingBeforeReturn()` calls `pollContinueWatching()` with no playback guard. `fadeOutThenDismiss` starts it in a `Task` on its first line after `isFadingOut = true`.
- [ ] **Step 6: No hold.** `plexPlaybackRefresh` posts `.plexDataNeedsRefresh` with no sleep.
- [ ] **Step 7: Build.** `xcodebuild build -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)'`, expect `BUILD SUCCEEDED`.

### Task 3: Home's Menu Actions and Triggers (tvOS)

**Files:**
- Modify: `RivuletCore/MediaProvider/WatchStateRouting.swift`
- Modify: `Rivulet/Views/Media/PlexHome/UIKit/PlexHomeViewController.swift`
- Modify: `Rivulet/Views/TVNavigation/UIKit/RootShellViewController.swift` (`expandSidebar`)
- Modify: `Rivulet/Views/Media/PreviewCarousel/UIKit/PreviewCarouselViewController.swift` (`performDismissMorph`)
- Modify: `Rivulet/Views/Media/MediaDetail/UIKit/MediaItemDetailPageViewController.swift` (its dismissal)
- Test: `RivuletTests/Unit/WatchStateRoutingTests.swift`

**Interfaces:**
- Produces: `static func leavesNoSuccessor(_ item: MediaItem) -> Bool` on `WatchStateRouting`: false for `.episode`, true otherwise.

- [ ] **Step 1: Write the failing test**

```swift
func test_leavesNoSuccessor_isFalseOnlyForAnEpisode() {
    XCTAssertTrue(WatchStateRouting.leavesNoSuccessor(movie))
    XCTAssertFalse(WatchStateRouting.leavesNoSuccessor(episode))
}
```

- [ ] **Step 2: Implement `leavesNoSuccessor`, run the test, expect pass**
- [ ] **Step 3: One hide for every server.** `removeFromContinueWatchingOptimistically` becomes
  `hideFromContinueWatching(_ item: MediaItem, shelfLocation: (sectionID: HomeSectionID, itemIndex: Int)?, notifies: Bool, change: @escaping () async -> Void)`.
  It inserts `item.ref` into `pendingCWRemovals` (now `Set<MediaItemRef>`), sets `pendingShelfRemoval`, applies the snapshot, then in a `Task` awaits `change()`, `dataStore.refreshContinueWatchingIfStale(olderThan: 0)` and, for a selected-server item, `dataStore.refreshLibraryHubs()`. It then removes the ref, applies the snapshot, and posts `.plexDataNeedsRefresh` when `notifies`. The three `pendingCWRemovals` filters compare `ref`.
- [ ] **Step 4: Both actions through the seam.** `tileMenuSections(for:isContinueWatching:shelfLocation:canRefreshMetadata:)` replaces the handlers of Mark as Watched and Remove from Continue Watching on every Continue Watching card, merged or single. Copies are `[item] + (mergedCWOthers[item.ref] ?? [])`. Remove hides and calls `removeFromContinueWatching` on each copy's provider. Mark as Watched calls `markPlayed` on each copy's provider: it hides with `notifies: true` when `WatchStateRouting.leavesNoSuccessor(item)`, and otherwise runs through `changeOnServer`.
- [ ] **Step 5: Triggers.** `expandSidebar`, `performDismissMorph` and the episode page's dismissal each start `Task { await PlexDataStore.shared.refreshContinueWatchingIfStale() }`.
- [ ] **Step 6: Build**, as Task 2 Step 7.

### Task 4: iOS and Mac (`RivuletCore`)

**Files:**
- Modify: `RivuletCore/MediaProvider/HomeFeed.swift` (`HomeFeedLoader`)
- Modify: `RivuletCore/Client/BrowseStore.swift`
- Create: `RivuletCore/Client/BrowseStore+ContinueWatching.swift`
- Modify: `RivuletiOS/Plex/Home/IOSPlexHomeView.swift`, `RivuletMac/Home/MacHomeView.swift`
- Test: `RivuletTests/Unit/HomeFeedTests.swift`

**Interfaces:**
- Consumes: `WatchStateRouting.leavesNoSuccessor(_:)`.
- Produces: on `HomeFeedLoader`, `func refreshContinueWatching(_ providers: [any MediaProvider]) async`. On `BrowseStore`, `func refreshContinueWatching() async` and `func refreshContinueWatchingIfStale(olderThan interval: TimeInterval = 10) async`.

- [ ] **Step 1: Write the failing tests**

```swift
func test_loader_refreshContinueWatching_replacesOneServersRowAndKeepsItsShelves() async throws
// load plex with CW [a] and one shelf; set [b]; refresh. published.last: continueWatching == [[b]], same shelves.

func test_loader_refreshContinueWatching_aFailedFetchKeepsTheRow() async throws
// continueWatchingError set; refresh. No new publish; the loader's row is still [a].

func test_loader_refreshContinueWatching_isDroppedWhenAFullLoadStartsDuringIt() async throws
// Hold the refresh's fetch on a gate, start load(...), release. The refresh's answer is not applied.
```

- [ ] **Step 2: Run them, expect failure**

Run: `xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' -only-testing:RivuletTests/HomeFeedTests`

- [ ] **Step 3: Implement the loader method.** It notes `generation`, asks every provider that has an entry in `servers` at once for `continueWatching(limit: HomeFeed.continueWatchingLimit)`, returns when `generation` moved, sets each answered server's `continueWatching`, and calls `publish()` when one changed.
- [ ] **Step 4: Run the tests, expect pass**
- [ ] **Step 5: `BrowseStore`.**
  - `refreshContinueWatching()` returns unless `hasRefreshed && !isLoadingContent`, stamps `lastContinueWatchingRefresh`, and calls the loader with `allProviders`.
  - `watchStateDidChange()` awaits it before `refresh()`.
  - `hiddenContinueWatching: Set<MediaItemRef>` filters cards in `mergeContinueWatching()` (a card is hidden when any copy's ref is in the set).
  - `setWatched(true, for:)` on an item where `leavesNoSuccessor`, and `removeFromContinueWatching(_:)`, insert the ref and re-merge before the server call, and remove it after `watchStateDidChange()` or when the call throws.
  - `BrowseStore+ContinueWatching.swift`: `observeContinueWatchingTriggers()`, called from `init`. It tracks playback from `.plexPlaybackStarted` and `.plexPlaybackStopped`, refreshes on `.plexPlaybackStopped` and on `HostPlatform.willEnterForeground`, and runs a `Task` loop that sleeps 30 s and refreshes while `HostPlatform.isForeground()` and no video is playing.
- [ ] **Step 6: Home views.** Each Home view adds `.task { await browse.refreshContinueWatchingIfStale() }`.
- [ ] **Step 7: Build iOS and Mac**

```bash
xcodebuild build -project Rivulet.xcodeproj -scheme "Rivulet iOS" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Rivulet.xcodeproj -scheme "Rivulet Mac" -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO
```

### Task 5: Docs, Full Verification, Commit

**Files:**
- Modify: `CLAUDE.md` (Watch State section)

- [ ] **Step 1:** Replace the sentence that bans optimistic Continue Watching mutation with the rule: a card with no successor may be hidden ahead of the server, and nothing else is guessed. Add that Home's projection never waits on Top Shelf.
- [ ] **Step 2:** `swiftlint lint --strict`, expect no violations.
- [ ] **Step 3:** Run `ServerDataStoreTests`, `HomeFeedTests`, `WatchStateRoutingTests` and the playback reporting tests, expect pass.
- [ ] **Step 4:** Build tvOS, iOS and Mac one after another, expect `BUILD SUCCEEDED` three times.
- [ ] **Step 5:** Review the diff, then one commit including the spec and this plan (`git add -f Docs/superpowers/...`).
