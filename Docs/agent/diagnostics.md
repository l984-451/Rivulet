# Sentry / GlitchTip

## Sentry Error Patterns

**Reports go to self-hosted GlitchTip on Unraid.** The Sentry SDK and
`SentryBridge` are unchanged; only the DSN (an Xcode Cloud workflow secret, `SENTRY_DSN`) and the
dSYM upload URL point at `errors.gurleystudios.com`, which is public only for ingest
and CI's dSYM upload. Ingest needs an attested pass in the DSN path (`IngestPass`, from
insights-api `/v1/ingest-pass`): a device that can't attest never starts Sentry. Aspen
reports new issues and spikes (`glitchtip-watch.py` on Tower). Query it with the REST API (`/api/0/projects/rivulet/rivulet/issues/`,
token in `~/.config/rivulet/glitchtip-token`, LAN `http://192.168.1.140:8766`).
A tvOS **simulator** build defines `DEBUG` even in Release, so Sentry never runs
there unless `SWIFT_ACTIVE_COMPILATION_CONDITIONS` is overridden on the command line.

| Error | Likely Cause |
|-------|-------------|
| `FFmpeg avformat_open_input failed` | Bad stream URL, network issue, missing transcode params, or Plex returned an HTML error page instead of a stream |
| `Demuxer: no streams found` / `unsupported codec` | AetherEngine probe failure — check the engine's demux logs |
| `HLS transcode session failed` | Incomplete transcode URL parameters |
| `HTTP 500 on /hubs` | Plex server issue (not client-side) |
| `NSURLErrorDomain -999 cancelled` | User navigated away, request timeout |
| Aether/AVPlayer startup fatal → auto HLS fallback | Expected: ContentRouter falls back to `.hls` once at current playback time |

### Settings usage

`SettingsUsageTelemetry` (RivuletCore, scheduled by `SentryStartup` on all three apps)
sends one "Settings snapshot" log a day: each setting's stored value by its `UserDefaults`
key, never display text, `default` when never written. Its keys are `SyncCatalog.exactKeys`
plus a short device-local list; a new setting worth counting that does not sync goes in
that list. The report is `glitchtip/settings-usage.py` in the private unraid repo.

### Performance tracing

Sampling is driven by `options.tracesSampler`, **not** a flat `tracesSampleRate`.
Transactions we deliberately measure (e.g. `live.join`) return 1.0; everything
else returns 0.05, because `enableSwizzling` otherwise emits a transaction for
every UIViewController appearance and HTTP request, and a saturated quota makes
Sentry drop spans server-side (biasing the named measurements, not just thinning
them). Add new measured transaction names to the sampler's 1.0 branch; do not
restore a flat 1.0. Start transactions through `SentryBridge.startTransaction`,
which no-ops in DEBUG.

**Never send stream URLs to Sentry.** Xtream-style IPTV paths embed credentials
(`/live/user/pass/id.ts`) and Plex URLs carry tokens. Derive a category and send
that (see `LiveJoinTelemetry`), or use `SensitiveDataRedactor.safeURLString`.
