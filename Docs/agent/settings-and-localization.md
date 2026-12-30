# Settings and UI text

### UI text and localization (#457)

Every string a user reads goes through the String Catalog
(`Rivulet/Localizable.xcstrings`, `RivuletiOS/…`, `TopShelfExtension/…`; English
is the source, keys are the English text). Xcode extracts a literal only when it
is passed as a localizable type, so:
- **Funnels take `String.LocalizationValue`**: `SettingsRowItem(title:)`,
  `SettingDescriptor`, `EntryStep`, `TileMenuAction`, `MusicMenuItem`,
  `CardStepperConfig`, `presentConfirm`. Pass a bare literal. Text that isn't
  ours (server, library, channel, profile names) goes through `verbatim:`.
  Never add a same-label `String` overload: Swift picks it for literals and
  nothing is extracted (measured).
- **Anywhere else, `String(localized: "…")`.** SwiftUI `Text("…")` already is.
  The `unlocalized_ui_text` lint rule catches literals assigned to UIKit text.
- **Two meanings, two keys.** The same English word in two places shares one
  translation, so give the odd one out its own key:
  `String(localized: "streaming.home", defaultValue: "Home")`.
- **One literal per sentence**, interpolated (`"Resume S\(s), E\(e)"`), never
  concatenated pieces. Counts use one key (`"\(n) albums"`) with English plural
  variants in the catalog.
- **Display text is never an id.** A raw value that is persisted or matched stays
  English and gets a separate `title` (`LiveGenre`, `SubtitleMode`); a header's id
  comes from its English key (`LocalizedStringResource.key`).
- Changelogs, license text, brand names and codec/format tokens stay English.
- Building in Xcode syncs new keys into the catalogs; from the command line,
  `xcrun xcstringstool sync <catalog> --stringsdata <target's .stringsdata files>`.

### Adding Settings

Settings is **UIKit** on tvOS (the iOS app's settings are a SwiftUI Form in the Account sheet, `RivuletiOS/Settings/`). A page is a list of `SettingsRowItem` values built in
`Views/Settings/UIKit/SettingsPageModels.swift`; `SettingsPageViewController`
renders each one through `SettingsCell`. Add a row by adding a case to the
relevant page's builder, picking a `SettingsRowItem.Kind`:
- `.navigation` / `.navigationValue` - pushes another page (chevron)
- `.navigationAction` - runs `prepare` (stash the tapped item), then pushes a per-item page
- `.toggle` - On/Off toggle
- `.cycle` - cycles through options in place
- `.action` - runs a handler (supports `destructive:`)
- `.info` - read-only value
- `.option` / `.selectable` - checkmark rows on a picker page
- `.textEntry` - presents `TextEntryViewController`

Every row title renders at one size and weight; there is no per-row-kind
typography. The SwiftUI settings rows are gone (`SettingsComponents.swift` and
`UserProfileSettingsView.swift` are deleted) — do not reintroduce them.

**A form that collects several fields** (add-source, Jellyfin and Emby sign-in) builds its
rows from `EntryStep`s (`AddLiveTVSourceContent.swift`): one list of its fields.
Nothing opens on arrival; landing on a form and being made to type first read as
forced. Selecting any text row opens the system keyboard at once and Menu goes
straight back, as tvOS Settings does (measured: About > Name has no page between
the row and the keyboard). The keyboard's only header is the field's placeholder,
so the placeholder names the field and examples go in the row's description
panel. Only a field with suggestions (My Own Server's address) shows a page.

**A row's `key:` is not wired to anything by adding the row.** Nothing reads it
for you and nothing warns you, so a toggle can look and persist perfectly while
having no effect — the state issue #260 shipped in for 16 builds, after the UIKit
migration orphaned two keys whose only reader was the deleted SwiftUI library
view. When you add or touch a row, grep its key across the repo: a single hit, in
`SettingsPageModels.swift`, means dead. The Music page was withdrawn for exactly
this (`SettingsPageModels.music` returns no rows): `musicLoudnessNormalization`,
`musicCrossfadeDuration` and `musicShowQualityBadges` had no reader. Restore a row
only with its reader. Also check the reader re-renders on
`UserDefaults.didChangeNotification` if the surface computes from the key at
snapshot/render time, and never apply a display preference where it would be
written to a cache.

**Never put a subtitle/description inside a settings row.** Rows are title-only
so the list stays scannable and the focus target stays compact. Any descriptive
copy lives in the **left-side description panel**, which is driven by
`SettingsDescriptors.swift`. Register a descriptor keyed by the row's
`focusedSettingId` with an icon, color, and a clear description. The panel
updates as the user moves focus between rows.

**Word settings the way Apple does.** Name a toggle for the feature, never against
it ("Preview Card", not "Skip Preview"). The description says what the feature does,
as if it is on, in one short sentence where possible; never "On does X, Off does Y".
A picker's description says how its options differ.
