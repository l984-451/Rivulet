# Changelog, build and CI, PR review

## Common Tasks

### Release Notes / Changelog

Release notes live ONLY in the `changelogs` array in
`Rivulet/Views/Components/WhatsNewView.swift` (root `CHANGELOG.md` is a stub).
iOS has its own, `IOSChangelog.entries` in `RivuletiOS/Settings/IOSWhatsNew.swift`
(sheet at launch, Account → Changelog), and Mac `MacChangelog.entries` in
`RivuletMac/Settings/MacWhatsNew.swift` (sheet at launch, Help → What's New, Settings → General).
**All three platforms ship together from one `vX.Y.Z-<build>` tag, with one version and
build number** (since `1.3.0 (125)`; before that iOS used `ios-v*` tags and Mac `mac-v*`).
A release gets an entry under the same key in all three lists, each with only the lines
that apply to that app. `MARKETING_VERSION` is set by hand on every app and extension
target (10 places, not the test target) and must match across them.
Entries are keyed by build-qualified version (`"1.0.3 (65)"`), newest first.
Settings → About → Changelog renders the full history; the fresh-launch
"What's New" shows only the current build's entry.

**The build number in that key comes from the git tag, and nothing warns you
when it is wrong.** Xcode Cloud stamps its own build number on every run and
ignores the project's, so before tagging `vX.Y.Z-<build>` set Next Build Number
(Xcode: Cloud > product settings > Build Number) to that build;
`ci_pre_xcodebuild.sh` fails a tag run whose number differs. Every run uses a
number, failed and manual ones included, so an entry keyed to a build that never
ships is dead. The lookup is an exact match on
`"<CFBundleShortVersionString> (<CFBundleVersion>)"`; Settings → Changelog
falls back to `changelogs.first` on a miss, but the fresh-launch What's New
gates on `features(for:) != nil` with **no fallback**, so a mismatched key
silently means no panel at all. Before CI took the number from the tag it used
`latest TestFlight build + 1`, and one build that never reached TestFlight put
every build number in git permanently one ahead — five releases shipped with
the wrong notes or none. Build 73 does not exist for that reason. Write bullets as simple,
user-facing sentences (what users get, not internal details); no em dashes.
On tvOS, a line starting `> ` is a note from the maintainer, drawn with no dot at the
top of the entry, and `## ` is a bold heading.
Every AetherEngine bump gets a changelog line, and it states **only the
version** (`"Updated AetherEngine to X.Y.Z"`). Do not list what the engine
release fixes: engine internals are not the user's mental model, and a long
engine-fix paragraph crowds out the app's own notes.

## Build & Run

One-time setup: `RivuletCore/Config/Secrets.swift` is gitignored and required for **both** app targets to compile. Copy the template and fill in real values (or leave placeholders for a build that doesn't need Sentry/TMDB/etc. to actually work):

```bash
cp RivuletCore/Config/Secrets.swift.template RivuletCore/Config/Secrets.swift
```

**TMDB in a self-build**: the TMDB proxy answers only App-Attested App Store builds.
`Scripts/enthusiast-build.py --tmdb-key <key>` writes the gitignored `RivuletCore/Config/TMDBKey.txt`,
and `TMDBTransport` then asks TMDB directly through `TMDBDirectAPI`, which mirrors the private
`tmdb-proxy` worker's routes and reply trimming. A new or changed proxy route must be added there
too, or self-builds lose that feature (App Store builds are unaffected).

It lives in `RivuletCore/` rather than `Rivulet/Config/` because tvOS and iOS both start Sentry through `RivuletCore/Diagnostics/SentryStartup.swift`. `RivuletCore/Config/` (`TMDBConfig`, `InsightsConfig`, `SettingsStore`) and `Rivulet/Config/InputConfig` (tvOS-only) are tracked and present in a fresh clone. Copying the template is the whole step: every target uses Xcode buildable-folder references (`PBXFileSystemSynchronizedRootGroup`), so files are picked up from disk and never need adding to the project. Both `RivuletApp.swift` and `RivuletiOSApp.swift` read `Secrets.sentryDSN`, so neither app compiles without it.

Three shared schemes: `Rivulet` (tvOS), `Rivulet iOS` and `Rivulet Mac`. No SwiftFormat is configured.

SwiftLint is configured, but **every stock rule is off** (`only_rules: [custom_rules]`
in `.swiftlint.yml`). It is not a style checker here and has no opinion about force
casts, line length, or naming. It runs five project-specific rules (the fifth, `unlocalized_ui_text`): no SwiftUI on a
UIKit surface, no `UIHostingController` in a cell, no UIKit context menus (dead on
tvOS 26, iOS exempt), and no `#if os(...)` in `RivuletCore/` (the platform boundary;
the regex is line-anchored so comments may discuss the directive, and it deliberately
avoids `match_kinds` — a wrong kind name silently disables a custom rule). A PR gate
runs them on Linux; there is no local hook.

```bash
swiftlint lint --strict     # or: docker run --rm -v "$PWD":/work -w /work \
                            #       ghcr.io/realm/swiftlint:0.65.0 lint --strict
```

Do not add stock rules. A full run of the default set produced 129 violations and zero
bugs: all 43 `force_cast` hits were `dequeueReusableCell(...) as! Cell` or
`layer as! CAGradientLayer` behind a `layerClass` override, and all 14 `force_try` hits
were test fixtures. The bar for a new rule is that when it fires, the response is to fix
the code rather than suppress the rule.

```bash
# Build for tvOS Simulator
xcodebuild -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' build

# Build for device
xcodebuild -scheme Rivulet -destination 'platform=tvOS,name=My Apple TV' build

# Run the full unit test suite (RivuletTests, XCTest, @testable import Rivulet)
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV'

# Run a single test class or method
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' \
  -only-testing:RivuletTests/MediaItemTests
xcodebuild test -scheme Rivulet -destination 'platform=tvOS Simulator,name=Apple TV' \
  -only-testing:RivuletTests/MediaItemTests/test_id_returnsRef
```

Most tests live in `RivuletTests/Unit/` (mirrors `Rivulet/` roughly by feature — Parsers, Playback, Player, Preferences, Services, Siri, etc.), with shared fixtures/mocks in `RivuletTests/Fixtures/`, `RivuletTests/Helpers/`, `RivuletTests/Mocks/`. A few sit at the `RivuletTests/` root (`PlexDeviceDecodingTests.swift`).

**Building requires full Xcode** (not just Command Line Tools) since it's tvOS. There is still no CI test run — run tests locally. CI is split across two systems: **Xcode Cloud** archives and publishes to TestFlight (one workflow, "Default", with three Archive actions: `Rivulet` tvOS, `Rivulet iOS`, `Rivulet Mac`; one run is one build number for all three), its scripts in `ci_scripts/` (write `Secrets.swift` from env, the package-trait guard, the tag/build-number check, dSYMs to GlitchTip, tvOS and iOS IPAs to the tag's GitHub release as `Rivulet.ipa` and `Rivulet-iOS.ipa`), and `.github/workflows/` holds the SwiftLint gate, two Claude review/mention bots, an Aether pin guard, and three build checks (`build-ios.yml`, `build-mac.yml`, `build-tvos-core.yml`). The build checks are manual (`workflow_dispatch`) since 2026-11-30: the hosted `xcode-27` runner was often not acquired in time and failed runs that never built. So a change to `RivuletCore/**` or the project file must be built locally for all three apps before it merges. `build-your-own.yml` is for users: it builds an unsigned tvOS IPA with the self-build options in their fork, and refuses to run in this repo. Codemagic was retired 2026-12-16; its pipeline is kept in `Scripts/codemagic.yaml` (inert there, Codemagic reads only the root).

**One Xcode everywhere: the `.xcode-version` pin.** The build checks read it, the Xcode Cloud workflow's Xcode must be set to the same version by hand, and it must equal the Xcode you build with locally (27.3 today). When you upgrade local Xcode, bump the pin in the same commit (and the checks' `runs-on` image on a major). The type checker is the reason: a newer compiler accepts expressions an older one gives up on ("unable to type-check this expression in reasonable time"), so a mismatch passes every local build and breaks CI after the push. It happened twice before the pin (`e602163`, the favorites sort in `LiveTVDataStore`).

**No `.metal` files.** Compiling one needs Apple's separate Metal Toolchain download, which the GitHub runners (and likely Codemagic) lack: the tvOS check failed on it once. Ship a shader as source and compile it at runtime with `makeLibrary(source:)`, as `WelcomeGlowShader` does.

**The Simulator does not fully mimic Apple TV**, especially for focus-engine behavior. Treat Simulator-only verification of tvOS focus/remote-input changes as provisional; say so rather than declaring it fixed.

**`Docs/` is gitignored** (untracked on purpose, `c89b52d`), though some files under it are force-added and do ship: the `superpowers/` plans, specs and handoff, `handoff/`, `release/screenshots/` (App Store art), and `AETHER_ENGINE_STARTUP_NOTES.md`. What is *not* in the repo is `Docs/RIVULET_PLAYER.md` and `Docs/DESIGN_GUIDE.md`, both referenced throughout CLAUDE.md and these notes; they live only on the maintainer's machine. The `aether-update` and `rivulet-tvos-uikit` skills referenced in CLAUDE.md and these notes are also absent — `.claude/` is gitignored with nothing force-added. If a referenced doc or skill is missing in your environment, say so and proceed carefully rather than guessing its contents.

## PR Review Standard

Every PR review — contributor or AI-generated — requires two assessments, not one:

1. **Technical**: Will it work? Bugs, Swift 6 correctness, edge cases, regressions.
2. **Fit**: Does it belong in Rivulet? Apply these filters:
   - Does it match the design philosophy (ui-and-design.md) (Simplicity First, no "just in case" features)?
   - Is this better owned by the OS/platform? (If AVPlayer / AetherEngine gets it for free, defer to the system rather than replicate.)
   - Does it add ongoing maintenance surface the project has to own?
   - Does it pull Rivulet toward a focused, calm product or away from it?

Good code that adds the wrong thing is still a no. A verdict of MERGE requires both assessments to pass.

**Re-check the head SHA immediately before posting a review**, not just before
starting one. `gh pr view N --json headRefOid,files,state,isDraft` — compare
against the SHA the review was written from. `mergeable` and the merge-base can
both be unchanged while the author has pushed a fix; a changed file count is the
visible tell. A submitted review cannot be retracted: deleting one returns 422,
and dismissing silently no-ops on a closed PR, leaving only a follow-up comment
as cleanup.

**Approve a first-time contributor's checks before merging.** GitHub holds every check on their PR
until a maintainer approves it, also after our own push to their branch. Closing or merging the PR
with checks on hold marks them failed and mails whoever pushed. After the last push, for each run in
`gh api "repos/l984-451/Rivulet/actions/runs?head_sha=<sha>"` with conclusion `action_required`:
`gh api -X POST repos/l984-451/Rivulet/actions/runs/<id>/approve`, wait for them to pass, then merge.
