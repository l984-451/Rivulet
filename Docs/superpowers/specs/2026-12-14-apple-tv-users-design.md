# Apple TV users: each person opens their own Plex profile

- **Date:** 2026-12-14
- **Status:** Built 2026-12-14; device verification owed
- **Platforms:** tvOS only. Apple TV users exist only there.
- **Servers:** Plex only. Only Plex has Home profiles; a Jellyfin or Emby sign-in is one user.

## Intent

An Apple TV can have several users (Control Center, hold the TV button). Today Rivulet
ignores them: whoever opens it gets the Plex profile used last, by anyone. The owner
wants Rivulet to know which Apple TV user is on and open that person's Plex profile, with
a setting to turn it off.

## Goals

- Each Apple TV user opens Rivulet in the Plex profile they used last.
- Everything else stays one shared Rivulet: servers, sign-ins, Live TV sources, settings.
  A second Apple TV user never sees the setup screen because of this feature.
- A setting turns it off. Off behaves exactly like today.
- An existing install keeps its setup and sign-ins through the update.

## Non-goals

- Matching an Apple TV user to a Plex profile by name or account. tvOS exposes no name
  and no identity (see "What tvOS gives").
- A new picker or a first-run question. A user with no profile of their own yet gets
  the profile today's Rivulet would open.
- Per-person settings. Subtitles, Home rows and the rest stay shared.
- iOS, Mac, Jellyfin, Emby.

## Anti-goals

- Any update path that signs a household out or sends anyone back through setup.
- One person reaching another's PIN-protected profile through this feature when it is on.
- Two Apple TV users with their own iCloud accounts signing the household out through
  iCloud sync.

## What tvOS gives

Sources: the tvOS 27.2 SDK headers (`TVUserManager.h`, `SecItem.h`), Apple's
"Mapping Apple TV users to app profiles" sample, WWDC22 110384 and WWDC20 10645, and
the open-source apps under "Prior art".

- **No identity API.** `currentUserIdentifier`, its change notification,
  `presentProfilePreferencePanel` and the other mapping calls are
  `API_DEPRECATED(..., tvos(13.0, 16.0))`, and the header says the `get-current-user`
  capability "is no longer supported". Sodalite measured the identifier returning nil
  on tvOS 26. (High confidence.)
- **The entitlement `runs-as-current-user-with-user-independent-keychain`** makes tvOS
  launch the app as the current Apple TV user. UserDefaults, the app's files, the
  Keychain, iCloud key-value storage and CloudKit are then that user's own. (High.)
- **`kSecUseUserIndependentKeychain: true`** on a Keychain query reaches one store every
  Apple TV user shares. It is the only shared storage Apple documents.
  `API_AVAILABLE(tvos(16.0)) API_UNAVAILABLE(macos, ios, ...)`. (High.)
- **`TVUserManager().shouldStorePreferencesForCurrentUser`** (tvOS 16+, not deprecated)
  is false when the Apple TV has one user or the app lacks the entitlement. (High.)
- **A user switch terminates the app** after a short grace period, and tvOS relaunches it
  for the new user if it was in front (WWDC20; Sodalite measured it on two Apple TVs on
  26.6). Early tvOS 26 builds killed the app only on the first switch, so a warm process
  kept the earlier user's storage; Sodalite saw that fixed by 26.6. (Moderate: the build
  that fixed it is unknown.)
- **Existing data.** Apps without the entitlement "use the resources of the Default
  User" (WWDC22), the Apple TV's first user. Sodalite added the entitlement over existing
  installs and nobody had to sign in again, and a second user saw none of the first
  user's data. So after the update the Default User keeps everything and every other user
  starts empty. (Moderate: inferred from Sodalite's notes; unmeasured here.)
- **App Group and Top Shelf.** Unknown whether the App Group container is split per
  user. Silo assumes split, Plozz assumes shared; neither measured it. An Apple forum
  thread (668938) reports Top Shelf not updating per user. (Unknown; measured in the
  verification plan.)
- **Background Assets (the speech model).** Unknown whether a downloaded asset pack is
  visible to every user. (Unknown; measured.)

## Prior art

- **Sodalite** (Jellyfin, AetherEngine's author). Adopted the entitlement, reverted it
  over the early tvOS 26 switch bug, re-adopted it after measuring 26.6 clean. Never uses
  the shared Keychain: every Apple TV user keeps their own servers and logins.
- **Silo** (`silo-apple`, spec `2026-08-11-profile-launch-and-tvos-user-mapping-design`).
  Closest to this design: tokens and the server list in the shared Keychain (the server
  list as one small JSON item), the active profile and PIN proof per Apple TV user, the
  entitlement on Top Shelf too. Validated in the simulator only.
- **Plozz.** Shared sign-in and profile set in the shared Keychain, the selected profile
  per Apple TV user. Its Keychain store reads the shared copy first, falls back to the
  current user's own partition, and promotes what it finds there, because items written
  before the update are in that partition.
- **Plezy, Swiftfin:** no Apple TV user support.

## Approaches

| | What it does | Trade-off |
|---|---|---|
| A. Apple's model as-is | Entitlement, tokens in the shared Keychain, everything else per user | Least code. Every Apple TV user goes through Rivulet's setup and settings once, and the off switch cannot undo the split. |
| **B. One shared Rivulet, per-user profile (chosen)** | Entitlement, plus a shared copy of the app's preferences in the shared Keychain; only the profile keys stay per user | More code and a launch-time restore step. Matches the goals and makes the off switch mean what it says. |
| C. Map users by `currentUserIdentifier` | The pre-tvOS 16 API | Dead: deprecated, returns nil, capability unsupported. |

The owner chose B. Sodalite is approach A, Silo and Plozz are close to B.

## Design

### Entitlement

`com.apple.developer.user-management = [runs-as-current-user-with-user-independent-keychain]`
in `Rivulet/Rivulet.entitlements` and `TopShelfExtension/TopShelfExtension.entitlements`.
`AssetPackExtension` gets it only if the verification plan shows the speech model is
invisible to a second user without it.

### Storage classes

Every piece of state is one of three classes.

| Class | Where it lives | What |
|---|---|---|
| **Household** | The current user's own UserDefaults and Keychain, mirrored to the shared Keychain | Everything not listed below: servers and sign-ins, Live TV sources, every setting, `setupComplete`, `plexClientIdentifier`, per-profile setting families (they are already keyed by profile) |
| **Profile** | Per Apple TV user while the feature is in effect; household otherwise | UserDefaults: `selectedPlexUserId`, `selectedPlexUserUUID`, `selectedPlexUserName`, `selectedPlexUserRestricted`, `selectedPlexUserContentLimited`, `plexContentUserID`, `profilePickerLeftAppAt`. Keychain: `plexProfileSession`, `plexPin_*`, `plexProfilePlexToken_*` |
| **This user** | Always per Apple TV user | `iCloudSyncEnabled` and all of iCloud sync's own bookkeeping; the household mirror's own markers; App Attest Keychain items (`AppAttestClient`), so each Apple TV user attests on their own and no counter is shared. The ingest pass (`IngestPass`) stays household: it is a short-lived pass, not a key |

"In effect" means the setting is on and `shouldStorePreferencesForCurrentUser` is true.

Not covered by any class, and fine per user: image and card caches, the Live TV guide
cache, files under Caches and Application Support. Each Apple TV user rebuilds their own.
The SwiftData store holds nothing: its seven models are registered and never fetched.

### The household mirror (UserDefaults)

A new type in `RivuletCore/` (name left to the builder) keeps one shared Keychain item
holding the household keys of the app's UserDefaults domain.

- **Restore at launch, before anything reads UserDefaults.** The first code in
  `RivuletApp.init` (the `sharedModelContainer` initializer runs earlier and reads no
  defaults). It writes the household keys into this user's UserDefaults and removes
  household keys the shared copy no longer has. Profile keys are restored only when this
  user has none of their own (no `selectedPlexUserId`); that is how a new Apple TV user
  gets the profile used last. The restore first reads `profileMatchesAppleTVUser` from
  the shared copy (else this user's defaults) to know whether profile keys are per user.
- **Restore never deletes credentials.** If the shared item cannot be read or decoded,
  the launch carries on with this user's own defaults and the next save rewrites it.
  `PlexAuthManager`'s stale-install wipe (a Keychain token with no
  `plexHasPersistedSession` flag) must not fire for a new Apple TV user whose restore
  failed: the presence of the shared item counts as a prior session. That wipe stays as
  it is on iOS and Mac.
- **Reinstall keeps the setup** (owner decision, 2026-12-14). Keychain items survive
  deleting the app, so a reinstall on tvOS restores servers, sign-ins and settings from
  the shared copy. A new Apple TV user's first launch looks the same as a reinstall, so
  the two cannot be told apart anyway.
- **Save on change.** Debounced on `UserDefaults.didChangeNotification`, and flushed on
  `willResignActive` and `willTerminate`, since a user switch terminates the app.
- **Which keys.** Every key in the domain except the "This user" class and system-owned
  keys (prefixes such as `Apple`, `NS`, `com.apple.`, `SK`; the builder takes the exact
  list from a device's domain). Profile keys are always saved, so the shared copy holds the
  profile anyone used last; whether they are restored is the rule above.
- **Conflicts.** The whole shared copy is replaced on each save; the last writer wins.
  That is safe because two Apple TV users never run Rivulet at once: a switch terminates
  the app, the flush on terminate saves the outgoing user's changes, and the incoming
  user's launch restores them before changing anything.
- **Sign-out is household-wide**, as it is today on the one shared Rivulet. Removed keys
  leave the shared copy on the next save, and removed Keychain items go from both stores.
- **The first launch after the update.** Each user's first launch of this build writes a
  "joined" marker (This user class) after the restore. A user with `setupComplete` and no
  marker therefore holds a pre-update setup, since only the Default User ran Rivulet before
  the entitlement. The shared copy records whether it was seeded from such a setup. At
  launch:
  1. No shared copy, and this user has a setup: seed it from this user, marked pre-update
     when this user had no marker.
  2. A shared copy not seeded from a pre-update setup, and this user holds one: this user's
     setup replaces it. That covers a second user opening Rivulet first and setting it up
     from scratch: the Default User's real setup still wins when they open it.
  3. Otherwise: restore from the shared copy.

  This rule is a pure function with tests. Accepted edge: if the second user also signs
  out of everything before the Default User's first launch, that launch brings the
  pre-update setup back.
- **When it is idle.** On iOS and Mac the shared Keychain attribute is empty and the
  mirror never runs. On a tvOS device with one user it still runs: it is harmless, and a
  second user added later finds the household ready.

Size: about 7 KB in a simulator. The builder measures a long-used device before choosing
the Keychain item's format.

### Keychain scopes

`KeychainHelper` gains a scope per call: household (the default) or profile.

- The shared attribute comes from the host. RivuletCore cannot name
  `kSecUseUserIndependentKeychain` (unavailable on iOS and macOS) and may not use
  `#if os`, so the tvOS app injects `[kSecUseUserIndependentKeychain: true]` at launch,
  the same pattern as `PlexAPI.platform`. Everywhere else it stays empty and nothing
  changes.
- **Which services.** Household scope covers every item `KeychainHelper` writes under its
  default service (`com.rivulet.plex`: Plex, Jellyfin, Emby and Live TV credentials). Other
  services stay in the This user class.
- **Household reads** try the shared store, then this user's own partition. A hit in the
  own partition is moved to the shared store: written there, then deleted from the own
  partition. The delete is what stops a later sign-out by another user from being undone by the
  Default User's stale pre-update copy. When both stores hold the key, the
  shared one wins and the own one is never read.
- **Profile reads while the feature is in effect** use this user's own partition only,
  with no fallback to the shared store. That is what keeps a remembered PIN or an entered
  profile's token with the person who entered it.
- **Profile reads while it is not in effect** behave as household reads.
- **Writes** go to the store the read would hit first. **Deletes** remove both copies.
- `PlexProfileSession` already refuses a session whose `userID` differs from the saved
  profile (`content(...)` returns `.withheld`), so a profile selection and a session that
  come from different stores can never pair up wrongly.
- A new Apple TV user who gets the household's last profile has its keys but no session,
  so content is `.withheld` until `restoreOrSelectDefaultUser` enters the profile through
  plex.tv: the same path a launch takes today when the session is missing. Restoring
  `plexContentUserID` with the other profile keys is what makes it `.withheld` rather than
  `.unresolved`, which could fall back to the account's token.

### The setting

- **Match Apple TV User**, a toggle on the Appearance page under Profile Picker. Key
  `profileMatchesAppleTVUser`, default on, household class. Owner-only
  (`ownerOnlyRowIDs`). Shown only when the Apple TV has more than one user
  (`shouldStorePreferencesForCurrentUser`) and the Plex Home has more than one profile.
- Descriptor: "Opens the Plex profile each Apple TV user used last."
- Device-local, so not in `SyncCatalog`; counted in Settings usage telemetry's
  device-local list.
- Turning it on copies the current profile keys and profile Keychain items into this
  Apple TV user's own storage, so the person flipping it stays where they are. Others
  get the household's last profile until they pick their own. Turning it off makes
  the current user's profile the household's.

### How a launch picks the profile

| | Profile Picker off | Profile Picker on |
|---|---|---|
| **In effect, this user has a profile** | Their profile | Asked when the timer says so, timed per Apple TV user |
| **In effect, no profile yet** | The profile anyone used last; a PIN it needs is asked, since PINs are never carried over | Asked |
| **Not in effect** | Today's behavior | Today's behavior |

A profile that needs a PIN this Apple TV user never saved ends in the existing lock and
picker path (`needsProfileSelection`). No new UI.

### iCloud sync

iCloud sync's switch and bookkeeping are per Apple TV user, because the iCloud account
behind them is. What sync adopts goes to household storage, like any sign-in. From the
sync planner's view, a second Apple TV user turning sync on is a new device joining with
sign-ins already present, a case it already handles; it must not see the household's
accounts as removals. If two Apple TV users with different iCloud accounts both turn
sync on, their synced settings overwrite each other on each switch. That edge is
accepted and documented.

### Top Shelf

The extension runs with the same entitlement. If the App Group is per user, each Apple TV
user sees their own Continue Watching. If it turns out shared, Top Shelf shows the last
user's shelf, which is today's behavior.

### Code placement

- `RivuletCore/`: the household mirror, the Keychain scopes, the restore and seed rules as
  pure functions, the "in effect" rule. No `#if os`, no TVServices.
- `Rivulet/` (tvOS): the injected Keychain attribute, reading
  `shouldStorePreferencesForCurrentUser` (injected as a closure or value), the entitlements,
  the Settings row and descriptor, the flush on resign and terminate.
- `CLAUDE.md`: a standing exception (tvOS and Plex only), and a short rule that a new
  per-person key must join the profile list or it is shared.

### Order of work

The first device build carries the entitlements and measures the two unknowns (App Group
split, speech model visibility) before the Top Shelf and asset pack parts are final. The
work stays on a branch until the owner steps are done, since a build with the entitlement
cannot be signed without them.

## Known limits

- On early tvOS 26 builds a second user switch may leave the app running as the earlier
  user, so the earlier user's profile shows. That equals today's behavior; no workaround.
- The simulator cannot host a second Apple TV user. Only a device verifies this.

## Owner steps

- Enable the User Management capability on the app's and the Top Shelf extension's App
  IDs and regenerate their provisioning profiles (local and Codemagic).
- An Apple TV with two users for verification (the Living Room TV).

## Verification plan (device)

1. Install over an existing install. The Default User keeps everything. A second user,
   after the Default User has opened Rivulet once, sees the same servers, sources and
   settings and no setup screen.
2. A second user opens Rivulet first after the update and sets it up from scratch; then
   the Default User opens it and keeps their pre-update setup.
3. User A picks profile X, user B picks Y. Switching Apple TV users opens each in their
   own. With the setting off, both open the profile used last.
4. A remembers X's PIN. B, opening X for the first time, is asked for it.
5. A setting changed by A shows for B after a switch, including a change made seconds
   before the switch.
6. Top Shelf after a switch: whose shelf shows.
7. Generated subtitles as B: is the speech model there.
8. iCloud sync on for B only, with a different iCloud account: nobody is signed out.
9. Switch while a video plays: the app ends and relaunches cleanly.

## Left to the builder

Type and file names, the mirror's Keychain item format, the debounce interval, the exact
system-key prefix list, how "in effect" is injected, test layout, and where the
profile-scope parameter enters `KeychainHelper`'s API.
