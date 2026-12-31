# Captions, subtitles, content filter

## Captions

- **Captions are UIKit: `CaptionOverlayView`** (`Views/Player/UIKit/`), mounted as a
  plain subview above the video and below the chrome by both
  `PlayerContainerViewController` and `LiveTVAetherPlayerViewController`. Cues come
  from the engine's publishers via `SubtitleModel`; Live TV's remote-HLS direct path
  feeds the SAME view from `AVPlayerItemLegibleOutput`, and the VOD `hls` route
  from Plex's subtitles endpoint (below). One renderer, three sources.
  Do not add a second view, and do not mount it through a `UIHostingController`: that
  applies the tvOS title-safe inset to the content, so every caption margin is
  measured against the wrong box.
- **ASS/SSA renders through libass**, inside `CaptionOverlayView` as `ASSOverlayView`
  (one caption renderer, now with a libass layer). VOD loads with
  `preserveASSMarkup: true`, so an ASS track's cues arrive as raw event lines
  (`Body.assEvents`). `AetherPlayer` publishes `ASSTrackSource` (header plus the
  file's `fontAttachments`) and `sourceTime(atHostTime:)`, the frame-accurate
  clock the display link renders against. libass comes from our own
  `l984-451/LibassBuild` (one static xcframework, pinned `exactVersion`); do not
  swap in swift-ass-renderer, AssKit or mpvkit binaries.
  - **Video Override decides the path.** All three `allowsContent*` true (the
    default): libass. Any pinned: plain captions in the system style, keeping
    `\an`/`\pos`, dropping drawings. libass's selective style override is NOT a
    substitute: it never touches inline tags and skips positioned events.
  - **libass's ReadOrder dedupe is off** (`ass_set_check_readorder(track, 0)`):
    real files hardcode ReadOrder 0. `ASSOverlayView` dedupes on the engine's
    cue id (stamped once per session, kept across re-decodes); id 0 falls back
    to start plus line.
  - **Rail and Height stepper lift dialogue through `ass_set_line_position`**,
    which libass applies to non-positioned events only.
  - **libass renders ahead; the display tick never calls it.** `ASSRenderQueue`
    keeps ~500 ms of units (image + start/end) rendered on the libass queue: a
    new unit per display frame while libass reports a change, the last one
    extended while it doesn't. The tick picks the unit for `targetTimestamp`.
    Rendering inside the tick is what made tracked signs judder and trail
    (discussion 244); Infuse renders ahead the same way. Only a seek (playhead
    outside the queue by more than its window) resets it; falling slightly
    behind renders on from the playhead, or every tick resets into one stale
    frame and nothing shows for seconds (caught on device). The step widens to
    twice the measured cost when libass can't keep a frame's pace.
  - **Images composite into at most 4 regions**, one layer each
    (`ASSCompositor`), never one buffer over the union: a top sign plus bottom
    dialogue was ~30 MB per frame at 4K. Measured on a 2nd-gen Apple TV 4K
    (optimized build): ~4.5 ms per frame at 3840x2160. A Debug build is ~12x
    slower; never judge subtitle performance on Debug.
  - **Bumping libass**: run LibassBuild's `build.sh`, tag `<libass>-<rev>` (pinned
    `0.17.5-2` today) and never move a published tag, because SwiftPM records each
    tag's revision and refuses one that changes. The module map stays in
    `Headers/Libass/`: at the `Headers` root it collides with LibDovi's in the
    shared `include/` directory.
- **On the Plex `hls` route, text subtitles are drawn by the same libass layer.**
  `buildHLSDirectPlayURL(clientRendersTextSubtitles: true)` asks for an ASS
  subtitle target and adds `advancedSubtitles=text` (without it PMS still burns
  ASS in); `TranscodeSubtitleStream` reads `/video/:/transcode/universal/subtitles`
  and feeds `SubtitleModel` on AVPlayer's item clock. Measured on PMS 1.43.4:
  - The endpoint takes the running session's exact `start.m3u8` query; with no
    session it answers 400. `subtitleStreamID` there is ignored: the part's
    selection (`PUT /library/parts/<id>`) decides.
  - It is one chunked response (mislabelled `text/vtt`) held open for the whole
    playback, advancing only as video segments are fetched, so it needs the
    long-timeout session (`openEndedBytes`). Cue times are absolute media time.
  - Embedded ASS keeps its header and styles; font attachments do not come
    through. SRT arrives converted. PGS/VobSub still burn in.
  - A seek past the transcoded range closes the stream, and requesting it again
    starts a second session that kills the video, so the player restarts the
    transcode at the playhead instead (one extra rebuffer).
  RPlayer's old sidecar pipeline (`SubtitleManager`, `SubtitleOverlayView`) is
  deleted; do not revive it. Jellyfin's transcode still uses server subtitles.
- **Generated subtitles** (the player's subtitle menu, aether route only; the first
  pick downloads the model and the open menu shows its progress) are written from the content filter's speech model (`SpeechCaptions` groups
  the heard words into lines). With the filter on and not paused, words it would
  mute are shown as asterisks (`ContentFilterManager.CaptionFilter.maskedWords`). The track is id `generatedSubtitleId` (-2), added only
  to the menu (`subtitleMenuTracks`), never to `subtitleTracks`, so intent, Plex
  timeline ids and the filter's track logic never see it. While it shows, the
  overlay's model holds generated cues and the engine's cues (the filter's unseen
  read) wait in `engineCues`. The pick saves no preference; it carries on to the
  session's next items unless one has a real English track (`preferRealSubtitlesOverGenerated`).
- `SubtitleParser.swift` survived that cull and is NOT dead, but nothing in it
  renders: it serves the content filter. `VTTParser` reads `text/mcf+vtt` lists
  (`ContentFilterParsers`), and all three parsers (VTT, SRT, ASS) read a title's
  external subtitle file in full so language muting works with subtitles off and on
  the `hls` route (`ContentFilterSources`). Check for the type, not the filename,
  before deleting anything here.

### Content Filter (VOD)

A local VidAngel/ClearPlay-style filter: mute language, skip scenes, never touch the
file. Off by default (Settings → Playback → Content Filtering).
`ContentFilterManager`, owned by `UniversalPlayerViewModel`, merges three sources and
judges all of them against the user's settings at playback time:
1. **The title's own subtitle file**: the English external text stream Plex serves
   (`ContentFilterSources.transcriptStream`), fetched and scanned against
   `ProfanityDictionary` up front. It is the only language source on the `hls` route.
2. **The engine's subtitle cues**: the track on screen, or, with subtitles off and
   no other language source, an embedded English or unlabeled track the filter
   selects and reads unseen (`ContentFilterSources.silentTrack`,
   `syncSilentSubtitleRead`; no preference saved, the user's subtitles stay Off).
   Image tracks (PGS, VobSub, DVB) are read on device by `SubtitleImageReader`
   (Vision), in memory only. Aether route only.
3. **An imported MCF/EDL list** from the user's list source, the only source of
   scene skips. A folder source is searched by file name, IMDb id, then rating key.

Rules that look wrong until you know them:
- **An embedded subtitle stream cannot be fetched on its own.** It has no `key`,
  and asking PMS for one by stream id answers 501. That is why source 2 reads the
  engine's cues: the silent track is selected in the engine and never drawn. The
  engine holds one subtitle selection, so a track the user turned on always wins
  it, and the silent read only runs while theirs is Off.
- **Image cues are read ahead of the playhead**, one at a time and off the main
  thread, so a line's words are usually known before it is spoken. Text ranks
  before image and forced-only last when the silent track is picked.
- **A title with no English or unlabeled subtitle track cannot be language
  filtered**, and neither can an embedded-only title on the `hls` route. The rail
  says so instead of failing quietly (`ContentFilterSources.languageNotice`): "No
  Readable Subtitles", or "Use English Subtitles" when another language's track is
  on screen and blocks the silent read.
- **moviecontentfilter.com's `.mcf` download is not in real time.** It rescales the
  title onto 0–99:59:59.999 and leaves the player to map it back with the release's
  own start and end, which Rivulet can't know, so such a file is rejected as
  `.unsynchronized`. That site's EDL export takes the start and end and is the
  supported route. An MCF file is a full annotation, not a per-user filter, which is
  why `FilterCategory(mcfName:)` drops topics like product placement and kissing.
- **The list cache is keyed by the URLs a list would be fetched from**, not the
  rating key, so clearing or changing the source can't resurrect an old list. The
  cached copy is deleted only when every candidate answers "not found" (404/410, or
  S3's 403) or holds nothing usable; a timeout, a 5xx, a 401/429, or a page that
  isn't a filter list at all (a captive portal) leaves it in place.
- **Profanity Strength applies to profanity from every source**, imported lists
  included. EDL entries carry no severity and count as strong.
- **Only "fuck" matches inside a word.** Every other term is whole-word, because
  every other term has an innocent host ("Scunthorpe", "cocktail", romanized names).
- **The rail button pauses filtering for the current title only.** It shows only
  while filtering is on in Settings, and `reset()` clears the pause on every item.
