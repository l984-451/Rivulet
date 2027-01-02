# Artwork, layout, images, style, design philosophy

### Artwork analysis (Continue Watching, Top Shelf)

Two surfaces read the artwork before drawing over it, and they share one
analysis. `ContinueWatchingCardCompositor.analyse` (in
`ContinueWatchingCardPlacement.swift`) turns a still into `Signals`: face boxes,
a luminance grid, and Vision's attention and objectness maps. The scoring is pure
functions over those signals in the same file (`cost`, `chooseSlot`, `choose`,
`placement`), tested without Vision in `ContinueWatchingCardCompositorTests`.

- **Continue Watching card**: `ContinueWatchingCardCompositor` builds the card
  as one image (the still, a mirrored blurred band under it, a gradient), once
  per still, cached by `ContinueWatchingCardCache`. The title rests leading, on the
  floor (`restingPlacement`), and stays there while it reads (`goodEnoughCost`);
  it moves only when another spot reads clearly better (`moveMargin`), so a row
  keeps one look. `trailingCost` keeps it off the trailing edge unless needed.
  The same hold applies to Top Shelf through `chooseSlot`. The pause screen
  (`PauseScreenView`) does not read its artwork: its logo has a fixed place.
- **iOS and Mac cards** save the finished card too (`ContinueWatchingCardStore`: art, logo at card
  size, its place), keyed without server or token. Plex sends clear logos `no-cache` with no
  validator and at full size (4320 px, 1 MB measured), so nothing else keeps them between launches.
  Bump its `version` when the placement or the analysis changes.
  The heroes and detail pages take their logo from `TitleLogoStore` for the same reason (1200 x 360 px
  at most; raise `box` before drawing a logo larger than 400 x 120 pt). Both check the logo's address
  with the server after showing the saved one.
- **Top Shelf logo**: `TopShelfImageCompositor.placement` runs the same `choose`
  over its own candidate rects.
- **The Home hero does not read its artwork.** Its scrim is the Apple TV app's,
  constant black on every image (`HeroBackdropView`); do not bring back a
  brightness-driven boost (#342: it read as a dim filter next to Apple's).
- **Vision needs the CPU pin in the simulator.** The simulator can only build
  Vision's models on the CPU; without `setComputeDevice` under
  `#if targetEnvironment(simulator)` face detection fails there, `Signals.faces`
  is nil and each title stays where it started, which looks like scoring that
  does nothing. Even pinned, the simulator's saliency and objectness maps are
  junk: the same near-zero map for every image (measured 2026-10-20). Faces
  work, but almost every title stays on the floor. **Judge placement on a device
  or on a macOS bench** (swiftc the two pure files plus a small `main.swift`;
  the Mac's Vision returns real maps), never in the simulator.
- **Vision and drawing run on `ContinueWatchingCardCache`'s own serial queue
  (`ContinueWatchingCardCompositor.offPool`; that file extends the compositor),
  never in a `Task`.** On Swift's cooperative pool a few cards'
  analysis held every thread of a 3-core Apple TV (2nd-gen 4K), and image
  loads and Plex requests queued behind it: Home stayed empty on some
  launches. The simulator has the Mac's cores and never shows it. Top Shelf's
  composites (`TopShelfComposer`) run on the same queue, one at a time with the
  cards.
- **Tune the weights, never special-case a title.** A bad placement is fixed in
  `subjectWeight`, `faceWeight`, `travelWeight`, `comfortableLuma` or
  `trailingCost`, with the still added as a test case. A per-title exception fixes
  one card on one server.

### Content margin and tile grid

Every media surface (Home hero and shelves, library and watchlist grids, Search,
Discover, Person, the expanded detail with its below-fold rows and footer) rests
on one grid, measured against the Apple TV app's layout:
an **80 pt** side margin, **40 pt** between tiles, and a tile width that divides
the rest by the column count (`MediaRowMetrics.gridWidth`: 6 across = 260 for
posters and cast, 5 = 320 for Continue Watching, 4 = 410 for episodes, 3 = 560).
`MediaRowMetrics.rowLeading` is the one margin, and `tileGap` the one gap. Do not
write either number anywhere else.

- **The grid numbers are ARTWORK numbers; a cell is the lockup's frame.**
  `TVPosterView` and `TVCardView` rest their artwork short of their frame and grow
  into it on focus, so `MediaRowMetrics.Tile` derives the frame, the spacing
  between frames and the frame inset that put the artwork on the grid. Size a
  cell from `Tile.frame`, never from the artwork width.
- **The collapsed carousel card is the one exception to 80**: its content sits 160
  from the screen edge (120 card inset + 40), `PreviewCarouselGeometry.collapsedChromeInset`.
  The below-fold collection rests there untransformed and is pulled left by the
  difference on expand. Its sections set `contentInsetsReference = .none`: the
  collection's safe area changes with that pull, and a section measured from it
  moves outside the morph's clock.
- **`ShelfRowCell` shelves land on the grid exactly; the detail's episode, cast and
  trailer rails do not.** Those are orthogonal sections the focus engine scrolls:
  they rest on the margin, but a mid-rail landing is the engine's (measured: the
  focused view flush with x 1840 going right, about 80 pt past the margin coming
  back left). Insets and in-content padding do not change that; exact landings
  there mean hosting the rail the way `ShelfRowCell` does.
- Music (already at 80), Live TV (`liveLeading`, `EPGTheme.pageMargin`), Settings
  and the sidebar keep margins of their own.

### Glass UI Style

All focusable rows use consistent styling (see `Docs/DESIGN_GUIDE.md`):

```swift
// Background
.fill(isFocused ? .white.opacity(0.18) : .white.opacity(0.08))
.strokeBorder(isFocused ? .white.opacity(0.25) : .white.opacity(0.08), lineWidth: 1)

// Scale
.scaleEffect(isFocused ? 1.02 : 1.0)

// Animation
.animation(.spring(response: 0.3, dampingFraction: 0.7), value: isFocused)
```

## Common Tasks

### Image Loading

UIKit surfaces load remote images through `ImageCacheManager` (Music: `MusicChrome.loadArtwork`).
`.thumb`, the default tier, asks the server for a copy fitted inside 900 px (`ArtworkSizing` in
RivuletCore: the Plex photo transcoder at quality 95, `MaxWidth`/`MaxHeight` on Jellyfin and Emby)
and falls back to the file itself when the server will not size it. `.full` and `.logo` download
the file. So a `.thumb` load does not warm a later `.full` read of the same artwork: call
`warmOriginal` for that. Measured on PMS 1.43: 39 posters were 37.9 MB as files and 8.7 MB sized.
The remaining SwiftUI views use `CachedAsyncImage`:
```swift
CachedAsyncImage(url: imageURL) { phase in
    switch phase {
    case .success(let image): image.resizable()
    case .empty: ProgressView()
    case .failure: Image(systemName: "photo")
    }
}
```

**SVG goes through `SVGRasterizer`** (`RivuletCore/Images/`), reached from both image caches
when ImageIO declines the bytes (ImageIO and `UIImage` have no SVG decoder, measured on tvOS and
iOS 27). That file is the only importer of SwiftDraw, which crashes or hangs on hostile files, and
a logo URL comes from the IPTV provider. So `SVGSafetyCheck` runs first, and `SVGRasterizerTests`
pins each case. Fuzz again when bumping SwiftDraw: 24,000 mutated files found the last two.

## Design Philosophy

From `Docs/DESIGN_GUIDE.md`:

- **Simplicity First**: Remove rather than add. The interface should feel calm.
- **Elegant Restraint**: Subtle effects (2% scale, soft glow) over flashy ones.
- **Liquid Glass**: Translucent backgrounds with subtle borders (tvOS 26 aesthetic).
- **Subtle Motion**: Small scale effects, natural animations.
- **Invisible Complexity**: Complex features should feel simple to use.

**Design Don'ts**:
- No over-decoration (gradients, unnecessary shadows)
- No aggressive animations (bouncing, overshooting)
- No redundant icons/labels
- No "just in case" features

## Why UIKit, not SwiftUI (the captions example)

The subtitle overlays were
the worked example (ported to `CaptionOverlayView` in `2e5989c`), and staying in
SwiftUI had cost three hacks UIKit does not need:
- SwiftUI `Text` has no stroke, so the caption outline drew the whole string 8
  times at offsets. `NSAttributedString` with a negative `.strokeWidth` is one pass.
- A text box cannot be measured without a layout pass, so cue placement estimated
  half the box height and was wrong for multi-line cues. `boundingRect` is exact.
- `LiveTVAetherPlayerViewController` wrapped the overlay in a `UIHostingController`
  and rebuilt its root view from five call sites, because nothing observes the
  player from SwiftUI. A plain subview needs none of that.
