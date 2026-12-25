# Apple TV Users Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each Apple TV user opens Rivulet in the Plex profile they used last, while servers, sign-ins, sources and settings stay one shared Rivulet.

**Architecture:** The tvOS app adopts `runs-as-current-user-with-user-independent-keychain`. `KeychainHelper` gains a household scope backed by the shared Keychain (attribute injected by the tvOS host). A new `HouseholdDefaults` mirrors the app's UserDefaults domain into one shared Keychain item, restored at launch; Plex profile keys stay per Apple TV user while "Match Apple TV User" is in effect.

**Tech Stack:** Swift, Security (SecItem), TVServices (`TVUserManager`), XCTest.

**Spec:** `Docs/superpowers/specs/2026-12-14-apple-tv-users-design.md`

## Global Constraints

- RivuletCore: no `#if os(...)`, no `TVServices`, never names `kSecUseUserIndependentKeychain` (iOS/macOS-unavailable). The tvOS host injects it.
- iOS and Mac behavior must not change: with `KeychainHelper.householdAttributes` empty, every path equals today's.
- Setting key `profileMatchesAppleTVUser`, default on, title "Match Apple TV User", descriptor "Opens the Plex profile each Apple TV user used last."
- Profile keys (UserDefaults): `selectedPlexUserId`, `selectedPlexUserUUID`, `selectedPlexUserName`, `selectedPlexUserRestricted`, `selectedPlexUserContentLimited`, `plexContentUserID`, `profilePickerLeftAppAt`. Profile Keychain items: `plexProfileSession`, `plexPin_*`, `plexProfilePlexToken_*`.
- This-user keys: `SyncCatalog.enabledKey`, `.stateKey`, `.accountStateKey`, `.accountPrintKey`, `.heldKey`, and the mirror's own `householdJoined`. App Attest items (service `com.gstudios.rivulet.attest`) are per user.
- Reinstall keeps the setup (owner decision).
- One commit when the work builds for tvOS, iOS and Mac, tests pass and the diff is reviewed. No push.

## Review Focus

1. The shared Keychain refuses the attribute (simulator, missing capability): every read and write must fall back to the user's own partition, exactly today's behavior. Test: `test_household_withoutSharedStore_readsAndWritesOwnPartition`.
2. Restore fails or finds a corrupt item: launch continues on local defaults and the stale-install wipe does not fire. Test: `test_decode_corruptBlob_returnsNil` plus the wipe guard reading `HouseholdDefaults.sharedCopyFound`.
3. A second user opens Rivulet first after the update and sets up from scratch: the Default User's pre-update setup still wins. Test: `test_launchAction_preUpdateSetupReplacesFreshCopy`.
4. A sign-out by one user must stay signed out: promotion moves own-partition items (delete after a successful shared write). Device check 2.
5. Profile keys while in effect: a user with their own `selectedPlexUserId` keeps all their profile keys; a user without one takes all of the shared copy's. Tests: `test_restore_keepsOwnProfileKeysWhenFollowing`, `test_restore_takesSharedProfileKeysWhenNoOwnProfile`.

---

### Task 1: Keychain scopes

**Files:**
- Modify: `RivuletCore/Security/KeychainHelper.swift`
- AppAttestClient unchanged (as built): household scope applies only to the default service `com.rivulet.plex`, so App Attest's service stays per user by rule, as the spec says
- Test: `RivuletTests/Unit/Sync/KeychainScopeTests.swift`

**Interfaces:**
- Produces: `enum KeychainHelper.Scope { case household, thisUser }`; `static var householdAttributes: [String: Any]` (default `[:]`); `get(_:service:scope:)`, `set(_:forKey:service:scope:)`, `delete(_:service:)` (removes shared and own copies), `deleteAll(withPrefix:)` (both stores). `scope` defaults to `.household`, so existing call sites are unchanged.

- [ ] **Step 1: Write the failing test** `test_household_withoutSharedStore_readsAndWritesOwnPartition`: with `householdAttributes = [:]`, `set("v", forKey: k, scope: .thisUser)` then `get(k, scope: .household) == "v"`; `delete(k)` then `get(k, scope: .thisUser) == nil`.
- [ ] **Step 2: Run it** `xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' -only-testing:RivuletTests/KeychainScopeTests`; expect a compile failure (no `scope:`).
- [ ] **Step 3: Implement.** `query(...)` takes `shared: Bool` and merges `householdAttributes` when true. Household with a non-empty attribute: read shared, else read own and move it (shared upsert succeeds, then delete own). Household write: upsert shared; on `errSecMissingEntitlement` or `errSecParam` write own. `.thisUser` and empty attributes: today's code path (Mac file-keychain fallback intact). Delete and `deleteAll` cover shared (when the attribute is set) and own.
- [ ] **Step 4: Run the test**; expect PASS.

### Task 2: Household rules (pure)

**Files:**
- Create: `RivuletCore/Household/HouseholdDefaults.swift` (rules section)
- Test: `RivuletTests/Unit/Sync/HouseholdDefaultsTests.swift`

**Interfaces:**
- Produces, on `nonisolated enum HouseholdDefaults`:
  - `static let keychainKey = "householdDefaults"`, `joinedKey = "householdJoined"`, `matchKey = "profileMatchesAppleTVUser"`, `profileKeys: Set<String>`, `thisUserKeys: Set<String>`, `profileKeychainPrefixes = ["plexProfileSession", "plexPin_", "plexProfilePlexToken_"]`.
  - `static func isHousehold(_ key: String) -> Bool` (not this-user, not system prefix `Apple`, `NS`, `com.apple.`, `SK`).
  - `enum LaunchAction: Equatable { case none, seed(fromExistingInstall: Bool), replace, restore }`
  - `static func launchAction(hasShared: Bool, sharedFromExistingInstall: Bool, hasLocalData: Bool, joined: Bool) -> LaunchAction`
  - `static func restored(local: [String: Any], shared: [String: Any], profilesPerUser: Bool) -> (set: [String: Any], remove: [String])`
  - `static func snapshot(_ local: [String: Any]) -> [String: Any]` (household keys only, profile keys included)
  - `static func follows(matchSetting: Bool?, severalAppleTVUsers: Bool) -> Bool` (`(matchSetting ?? true) && severalAppleTVUsers`)
  - `static func encode(values: [String: Any], fromExistingInstall: Bool) -> String?` / `decode(_:) -> (values: [String: Any], fromExistingInstall: Bool)?` (XML property list)

- [ ] **Step 1: Write the failing tests:**
  - `test_launchAction_noSharedWithData_seedsAsExisting`: `(false, false, true, false) == .seed(fromExistingInstall: true)`
  - `test_launchAction_noSharedNoData_none`: `(false, false, false, false) == .none`
  - `test_launchAction_preUpdateSetupReplacesFreshCopy`: `(true, false, true, false) == .replace`
  - `test_launchAction_existingCopyWins`: `(true, true, true, false) == .restore`; `(true, false, true, true) == .restore`
  - `test_restore_keepsOwnProfileKeysWhenFollowing`: local `{selectedPlexUserId: 2, a: 1}`, shared `{selectedPlexUserId: 1, plexContentUserID: 1, a: 9}`, following: set `{a: 9}`, remove `[]`
  - `test_restore_takesSharedProfileKeysWhenNoOwnProfile`: local `{a: 1, b: 1}`, shared `{selectedPlexUserId: 1, plexContentUserID: 1, a: 9}`, following: set has `selectedPlexUserId: 1, plexContentUserID: 1, a: 9`, remove `["b"]`
  - `test_restore_notFollowing_sharesProfileKeys`: local `{selectedPlexUserId: 2}`, shared `{selectedPlexUserId: 1}`: set `{selectedPlexUserId: 1}`
  - `test_restore_neverTouchesThisUserKeys`: local `{iCloudSyncEnabled: true, householdJoined: true}`, shared `{}`: remove `[]`
  - `test_snapshot_dropsThisUserAndSystemKeys`: `{iCloudSyncEnabled, AppleLanguages, NSFoo, selectedPlexUserId, a}` → keys `{selectedPlexUserId, a}`
  - `test_decode_corruptBlob_returnsNil` and an encode/decode round trip with a `Date`, `Data` and nested array.
  - `test_follows`: nil+true → true; false+true → false; true+false → false.
- [ ] **Step 2: Run** `-only-testing:RivuletTests/HouseholdDefaultsTests`; expect compile failure.
- [ ] **Step 3: Implement** the rules section. `restored` compares with `NSDictionary`-style equality and only sets values that differ.
- [ ] **Step 4: Run**; expect PASS.

### Task 3: Household mirror runtime and profile scope

**Files:**
- Modify: `RivuletCore/Household/HouseholdDefaults.swift` (runtime section)
- Modify: `RivuletCore/Plex/PlexProfileSession.swift`, `RivuletCore/Security/KeychainHelper.swift` (PIN helpers), `RivuletCore/Plex/PlexAuthManager.swift` (stale-install wipe guard)

**Interfaces:**
- Consumes: Task 1 scopes, Task 2 rules.
- Produces: `static var severalAppleTVUsers = false` (host-set); `@MainActor static func start(defaults: UserDefaults = .standard)`; `@MainActor static func flush()`; `static private(set) var sharedCopyFound = false`; `static private(set) var profilesFollowUser = false` (current "in effect"); `static var matchSetting: Bool` (the stored setting, default true); `static var profileKeychainScope: KeychainHelper.Scope` (`.thisUser` when following, else `.household`); `@MainActor static func setMatchesAppleTVUser(_ on: Bool)` (writes the key, copies profile Keychain items into the scope that now applies, saves).

- [ ] **Step 1: Implement `start`.** Returns at once when `KeychainHelper.householdAttributes` is empty. Reads and decodes the shared item (sets `sharedCopyFound`), reads the match setting from the shared copy else local, sets `profilesFollowUser`, runs `launchAction`, applies it (seed/replace write `snapshot` with the flag; restore applies `restored`), sets `joinedKey`, then observes `UserDefaults.didChangeNotification` with a 1 s debounce on the main queue to save. A save with no shared copy yet writes `fromExistingInstall: false`; a save keeps the copy's flag otherwise and skips the write when the encoded string is unchanged.
- [ ] **Step 2: Route profile items through `profileKeychainScope`:** `PlexProfileSession.load/save/delete`, `profilePlexToken`/`saveProfilePlexToken`, and the `KeychainHelper` PIN helpers.
- [ ] **Step 3: Guard the wipe:** in `PlexAuthManager.init`, `hasPersistedSession` is also true when `HouseholdDefaults.sharedCopyFound`.
- [ ] **Step 4: Run all of Task 1 and 2's tests plus `RivuletTests/PlexProfileSessionTests` (if present) and `RivuletTests/Sync`**; expect PASS.

### Task 4: tvOS host, entitlements and the setting

**Files:**
- Create: `Rivulet/Services/AppleTVUsers.swift`
- Modify: `Rivulet/RivuletApp.swift` (first line of `init`), `Rivulet/Rivulet.entitlements`, `TopShelfExtension/TopShelfExtension.entitlements`, `Rivulet/Views/Settings/UIKit/SettingsPageModels.swift` (Appearance, after `profilePickerOnLaunch`; `ownerOnlyRowIDs`), `Rivulet/Views/Settings/SettingsDescriptors.swift`, `RivuletCore/Diagnostics/SettingsUsageTelemetry.swift` (device-local list), `Rivulet/Localizable.xcstrings`

**Interfaces:**
- Consumes: Task 3's `start`, `flush`, `severalAppleTVUsers`, `setMatchesAppleTVUser`.
- Produces: `enum AppleTVUsers { @MainActor static func install() }`.

- [ ] **Step 1: `install()`** sets `KeychainHelper.householdAttributes = [kSecUseUserIndependentKeychain as String: true]`, `HouseholdDefaults.severalAppleTVUsers = TVUserManager().shouldStorePreferencesForCurrentUser`, calls `HouseholdDefaults.start()`, and calls `flush()` on `willResignActive` and `willTerminate`.
- [ ] **Step 2: Entitlements:** `com.apple.developer.user-management` = `[runs-as-current-user-with-user-independent-keychain]` in both files.
- [ ] **Step 3: Row:** id `profileMatchesAppleTVUser`, `.toggle(get: { HouseholdDefaults.matchSetting }, set: { HouseholdDefaults.setMatchesAppleTVUser($0) })`, shown when `HouseholdDefaults.severalAppleTVUsers && PlexUserProfileManager.shared.hasMultipleProfiles`; add the id to `ownerOnlyRowIDs`; descriptor icon `person.2.badge.gearshape`; telemetry list gains `HouseholdDefaults.matchKey`.
- [ ] **Step 4: Build** `xcodebuild -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' build`; expect success, and the two strings present in `Rivulet/Localizable.xcstrings`.

### Task 5: Docs, full verification, commit

**Files:**
- Modify: `CLAUDE.md` (standing exception; a short "Apple TV users" note under Sidebar and profiles)

- [ ] **Step 1:** Add the CLAUDE.md lines.
- [ ] **Step 2:** Build tvOS, iOS (`generic/platform=iOS`) and Mac; run the full tvOS test suite; `swiftlint lint --strict`. Expect success, no new test failures against `main`.
- [ ] **Step 3:** Review the diff, then one commit on branch `apple-tv-users`.

### Task 6: Device verification (owner steps first)

Run the spec's verification plan on the Living Room TV with two Apple TV users. Record what the App Group and speech model checks show; add the entitlement to `AssetPackExtension` only if user B cannot see the model.
