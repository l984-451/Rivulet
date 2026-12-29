# Focus, remote input, menus, overlays

### Focus Management (tvOS)

**On the primary (UIKit) surfaces, focus is the UIKit focus engine**: `preferredFocusEnvironments`, `didUpdateFocus`, `setNeedsFocusUpdate`, and `pressesBegan` for Siri Remote input. Use the `rivulet-tvos-uikit` skill before writing or debugging any of it — the focus/press/morph traps there are already solved and are not guessable.

The SwiftUI primitives below apply only to the remaining SwiftUI surfaces (Live TV slots, nav shells). No custom focus scope manager; isolation comes from system mechanisms:

- **`fullScreenCover`** — automatic focus isolation for overlays/popups
- **The sidebar is the UIKit shell** (`RootShellViewController` + `ShellSidebarViewController`), not `TabView(.sidebarAdaptable)`: the shell drives sidebar/content focus (`expandSidebar` / `collapseSidebar`, the edge catcher), and `TVSidebarView` only builds tab content
- **`@FocusState` + `.onAppear`** — setting initial focus in presented views
- **`FocusMemory`** — remembers and restores focus within scrollable sections

```swift
// Section focus memory
.focusSection()
.remembersFocus(key: "uniqueSectionKey", focusedId: $focusedItemId)

// Initial focus in fullScreenCover (no Namespace/resetFocus needed)
.onAppear {
    focusedUserId = profileManager.selectedUser?.id
}
```

### Remote Input (every remote type)

**tvOS delivers remote input on two disjoint transports, and a surface must
handle both.** A touch-surface swipe (Siri Remote, iPhone Remote) arrives as
`.indirect` `UITouch`es feeding the focus engine and NEVER as an arrow
`UIPress`; d-pad and clickpad-edge clicks, IR and HDMI-CEC remotes, and
keyboards send ONLY discrete arrow `UIPress`es. The iPhone Remote emits NO
arrow presses at all, so any press-only interaction is a hard wall for it,
not a degraded one. Focusable surfaces get both transports for free — the
engine translates everything. A surface is broken exactly when it is
focusless AND single-transport, or when a needed hand-off is press-only.

- **New focusless directional surface → use `DirectionalInputBinding`**
  (`Services/Input/`). One call installs arrow-press taps, optional holds at
  `InputConfig.holdThreshold`, and `.indirect` swipe recognizers, funneled
  into one callback, so one transport cannot be adopted without the other.
  Adopters: `LiveTVPressCatcher`, `InfoPopupViewController`, Music's Now
  Playing anchor, `PhotoViewerViewController`.
- **A sometimes-focusable surface claiming swipes must gate in
  `gestureRecognizerShouldBegin`, never by bailing inside the handler.** A
  recognizer that begins has already cancelled the focus engine's move, so a
  handler-side bail still eats the swipe. The carousel's horizontal paging
  swipes shipped exactly this bug (claimed unconditionally, which made
  swiping between the detail action buttons dead on every touch remote); the
  gate is `state.isCarouselInputEnabled` in `PreviewCarouselViewController`.
- **Focusable surface whose press half is a declined-press `pressesBegan`
  override → `DirectionalInputBinding(gatedSwipesOn:)`.** The press override
  is correct there (engine acts first, declined presses bubble); the gated
  swipes are its touch-remote twin. The gate must claim exactly the moves
  the engine cannot perform, so reuse the press override's own predicate
  (the player's `contentOwnsPress`, the alphabet strip's `containsFocus`).
  Adopters: the Live TV guide (`EPGGuideView`), the player's content anchor,
  the library alphabet strip (`LibraryAlphabetBarView`), Music's scrubber and
  the open sidebar's Right-to-close (#440). The
  player's info panes don't need it: a `UIFocusGuide` between the pills and
  the pane carries Up and Down.
- **The hero pages both ways, as the TV app's does** (#440, #518).
  `HeroButtonRowView` takes the Right the engine declines from Next and the
  Left from Play in `pressesBegan`, plus gated swipes on the same predicates;
  focus stays put. Not an invisible focus stop past the row: paging rebuilt the
  row under it, focus stranded on the stop and every arrow key went dead. A
  click or short swipe that lands on Play or Next never pages, and one swipe is
  one page: a gesture counter (`MenuPressInterceptor.remoteGestures`) holds the
  rest of it. The exception is the TV app's long swipe: a swipe that walked along
  the row onto Play and keeps going asks the engine for another Left, and that
  request pages back (`passesPlay`). Right from Next mirrors it (`passesNext`):
  a 2 pt focusable view past Next (focusable only while Next is focused) gives
  the engine a Right to ask for, and every move into it is refused, so focus
  never lands there. A `UIFocusGuide` there was never asked (measured on
  device). Next is a bare chevron until focused.
  Left from Play pages back until the first item, where it opens the sidebar;
  Up and Menu reach the sidebar from any page (#500).
- **A focusless surface that hands some touches to another recognizer passes
  `swipeGate`.** The focusless binding claims its swipes unconditionally
  unless `swipeGate` is given; then each swipe asks it in
  `gestureRecognizerShouldBegin`. Music's Now Playing anchor is the adopter:
  over loaded lyrics with the controls hidden, vertical touches belong to one
  indirect pan that drags the lyric column, so the Up and Down swipes decline
  exactly when that pan may begin (one predicate, `lyricsBrowsable`).
  `onHoldEnd` reports a hold's release so a repeat can stop. Lyric browsing
  adds no focus item: `MusicLyricsPaneView` stays non-interactive, and showing
  the controls ends browsing.
- **Do not migrate an already dual-transport surface onto the binding.** It
  changes nothing at runtime and splits a tuned interaction across two
  mechanisms. Settings reorder (grab-gated press taps + swipes) stays
  hand-rolled on purpose.
- **A handler that claims a press at the WINDOW level must gate on focus
  containment, never on `isKeyWindow`.** `MenuPressInterceptor` swizzles
  `UIWindow.sendEvent`, which is earlier than every responder and every
  gesture recognizer, so a `MenuBackHandling` handler that wrongly returns
  true kills Menu inside whatever modal is on screen. A modal presents into
  the SAME window, so `view.window?.isKeyWindow` is TRUE while it covers
  you: it is not a frontmost test. Require the focused item to be a
  descendant of your own view (a presented VC's view is added to the window,
  never to the presenter's view, so this is exact). `RootShellViewController`
  shipped without that check in `cfb44f1` and, from the carousel's below-fold
  detail, expanded a sidebar buried under the modal and returned true —
  withholding the press from the system AND from the carousel's own `.menu`
  recognizer. Because the invisible expand flipped `sidebar.isExpanded`, the
  next press took the collapse branch and worked: **every other Menu press
  did nothing at all.** `PlexHomeViewController.handleMenuBack` had the check
  from the start, which is why only the shell absorbed the press.
- **A press a presented VC declines reaches its PRESENTER's `pressesBegan`.**
  The presented VC's next responder is the presenter, so a VC that overrides
  `pressesBegan` and presents anything must open with
  `guard presentedViewController == nil else { super.pressesBegan(...); return }`
  and gate its swipe recognizers the same way. Without it, Down on the show
  page's Watched alert also scrolled `PreviewCarouselViewController` behind it.
- **Both players share one control source: `PlayerRemoteInput`** (`Views/Player/UIKit/`).
  VOD (`PlayerContainerViewController`) and Live TV (`LiveTVAetherPlayerViewController`)
  forward presses to it and implement `PlayerRemoteInputHost`; each scrubs through its own
  `PlayerScrubSession` (VOD over the duration, Live over the timeshift window). How a click,
  tap, swipe, hold, edge click or ring jog is read lives there once, matching Apple's player
  (a click pauses and shows the timeline, a tap only shows it, swipes scrub only while
  paused). Never add input handling to one player alone.
- **The players' content state has ONE press owner.**
  `PlayerRemoteInput`'s press grammar handles Left/Right/Up/Down/Select whenever no
  control holds focus, reached from `ContentFocusAnchorView`, an invisible UIKit focus stop. Do not
  put focus back on a SwiftUI layer there (arrow presses to a focused SwiftUI
  item never reliably reached UIKit, which is why IR/CEC and clicks-only Siri
  Remotes could not skip: #212, #232, #305), and do not add a GameController
  listener for anything that also arrives as a `UIPress`:
  `RemoteInputHandler` (in `UniversalPlayerView.swift`, started by `PlayerRemoteInput`) acts only on input
  with no `UIPress` (clickpad rotation, shoulders, X). Tap-vs-hold is
  still duration-based (`DirectionalPressDetector`); how a held IR button
  arrives (#212) still wants InputProbe field data.
- **The focus engine's occlusion test is geometric, not hit-test based.** Any
  non-hidden view with alpha above zero that sits above an item's frame makes
  that item unfocusable, even with a clear background and a `hitTest`
  override returning nil. `UIFocusDebugger.checkFocusability(for:)` names the
  occluder. The library's A–Z strip shipped full-bleed once to host its centre
  letter and silently made every grid tile unfocusable: Left from a letter
  went to the shell's edge catcher, Select and Menu did nothing. A view that
  overlays a focus surface must be exactly its own footprint, and anything
  larger (the letter indicator) must be `isHidden` before a focus request.
- **Vertical focus scrolling is UIKit's own** on Home, Library, Search,
  Person, Season and the detail's lower rows (#631). The page picks where a
  row rests in `scrollViewWillEndDragging`; `NativeFocusScrollCoordinator`
  scrolls there itself when UIKit doesn't move. Do not bring back
  `isScrollEnabled = false` with a display-link driver: UIKit then never
  prepares the next row in idle time, and every row entry hitched on device.
- **A held Up/Down hands focus to tvOS's fast-scroll index bar**, even under
  `indexDisplayMode = .alwaysHidden`, and the hand-off bypasses
  `shouldUpdateFocus`. With native scrolling the bar scrolls the page itself.
  Left, Select and Menu bring focus back to a tile (`landFocusOnCenterTile`).
  Do not refuse the engine's repeat moves instead: after about 1.5 s it
  escalates past the collection to the sidebar.

### Context Menus (long-press)

**On tvOS 26, UIKit's context-menu machinery never engages** — not in this app, not in a clean-room control. A held Select press is delivered then cancelled at +0.4s and no configuration is ever requested. `UIContextMenuInteraction` / `contextMenuConfigurationForItemsAt` are dead ends; do not reach for them, and do not "fix" their absence.

The canonical menu is therefore hand-built: a plain `UILongPressGestureRecognizer` (needs a simultaneous-permissive delegate, or the collection view's own press recognizers force it to fail) feeding `TileMenuPopupViewController`, with actions built as `[[TileMenuAction]]` (inner arrays = divider-separated groups). `UIAction` is useless here — its handler can't be invoked programmatically. Builders live in `PlexHomeViewController.tileMenuSections`.

SwiftUI's `.contextMenu` *does* still work — the tvOS 26 breakage is UIKit-only. But do not reach for it on a UIKit surface: hosting each tile to get it re-introduces the per-cell `UIHostingController` the UIKit migration removed for its measured hitch cost. Nothing in the tvOS app uses it now.

**`UIButton.menu` with `showsMenuAsPrimaryAction = true` does work on tvOS 26** (verified in the tvOS 26.5 simulator, not yet on a device). Select opens the system glass menu, with checkmarks, subtitle rows and submenus, and Menu closes only the menu. Music uses it for every "..." button and for Sort and Filter (`MusicMenus.uiMenu`; Sort and Filter in `MusicBrowseViewController.refreshMenus`). Only long press needs the hand-built popup.

## Common Tasks

### Presenting a Focus-Isolated Overlay

Use `fullScreenCover` — it provides automatic focus isolation without manual scope management:

```swift
.fullScreenCover(isPresented: $showOverlay) {
    MyOverlayView(isPresented: $showOverlay)
        .presentationBackground(.clear)  // See-through to content behind
}
```

In the presented view, use `@FocusState` with `.onAppear`:
```swift
@FocusState private var focusedItem: String?

.onAppear {
    focusedItem = defaultItemId
}
.onExitCommand {
    isPresented = false
}
```

## Troubleshooting

### Focus Not Working in Overlay
UIKit surfaces (the usual case): consult the `rivulet-tvos-uikit` skill first. Two traps recur — `indexPathForPreferredFocusedView` must return a path whose cell EXISTS right now, and `setNeedsFocusUpdate` is ignored unless the requesting environment currently CONTAINS focus.

SwiftUI surfaces only:
- Use `fullScreenCover` for focus-isolated overlays (provides its own focus hierarchy)
- Set initial focus via `@FocusState` in `.onAppear`
- Use `.onExitCommand` for Menu button dismissal
- For transparent overlays, add `.presentationBackground(.clear)` to the cover content
