// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// The iOS release notes. Keyed "<CFBundleShortVersionString> (<CFBundleVersion>)", newest
/// first; CI takes the build number from the shared `vX.Y.Z-<build>` tag, so the key must match it.
/// A line starting with "## " is a heading; any other line is a bullet.
enum IOSChangelog {
    static let entries: [(version: String, lines: [String])] = [
        ("1.5.0 (151)", [
            "Search now understands what you mean. Describe a movie or show in your own words, like the plot, the genre or who's in it, and Rivulet finds it in your library",
            "Music has a new home: mixes for you, stations and top plays, arranged your way",
            "One search for it all: movies, shows, music and Live TV. @jhelgert @yorstebah",
            "Up Next shows the next episode over the credits, with a countdown",
            "AirPlay and Screen Mirroring now fill the whole TV, subtitles included",
            "Choose Light, Dark or System in the new Appearance settings. @cecoq",
            "Movie and show pages have quality badges and a full details sheet. @jhelgert",
            "New welcome screen, and Plex sign-in stays in the app. @jhelgert @priyanshuppal",
            "Filter your Favorites page to movies or TV shows. @DennisR-git",
            "Continue Watching and title logos show right away when you reopen the app",
            "Fly through your music: a big letter shows where you are as you scroll",
            "## Fixes",
            "Search no longer crashes the iPad app on a Mac",
            "What's New no longer opens empty after an update",
        ]),
        ("1.5.0 (150)", [
            "Added Seerr support! Big thanks to @tonycoco and @droplet-gag-saint",
        ]),
        ("1.4.2 (149)", [
            "TV shows list upcoming episodes after the latest one, with their air dates",
            "Jellyfin and Emby movies split into parts play all the way through",
            "Jellyfin and Emby list Recently Added shows by their newest episode",
            "Jellyfin's Continue Watching puts what you watched last first. @StagasaurusRex",
            "New Startup Controls setting starts videos with the controls hidden. @askthedads",
            "New Before Movies setting plays your Plex trailers and pre-rolls. @askthedads",
            "Home shows right away at launch, even before your servers answer",
            "Updated AetherEngine to 7.87.0",
            "## Fixes",
            "Rivulet no longer quits at launch if you left it on Live TV",
            "Fixed a crash on iPad with the Library menu open",
            "Fixed a freeze on iPad when you drag a panel such as Details over a video",
            "Fixed rare freezes while browsing and when theme music plays",
            "Play no longer picks a Plex version you deleted",
            "The title on Home's hero always matches its artwork",
            "Home's hero artwork reaches the edge of the screen on iPhone Duo",
            "Rivulet no longer mixes up Plex servers with the same name. @priyanshuppal",
        ]),
        ("1.4.2 (147)", [
            "Search your music lists, and swipe a song to queue or download it",
            "Versions list each file's name and details, and Home's hero has them too",
            "The Skip button fades after 8 seconds and stays in the player's controls",
            "Rivulet is available in Russian. @romartobashey",
            "## Fixes",
            "Rotating your iPhone during playback no longer freezes the app",
            "On iPad in portrait, a library picked in the sidebar opens",
            "Playback speed and quality choices open in a sheet that scrolls",
            "Fixed a freeze in the Live TV guide",
            "Play on AIOStreams picks the version with your addon subtitles",
            "Up Next plays an episode stored on a sleeping hard drive",
            "A bad sign-in from Plex no longer leaves Home empty until a restart",
            "Continue Watching keeps a show's logo when signs in the art name it",
            "Collections load from older Plex servers",
        ]),
        ("1.4.1 (145)", [
            "Edit the Music page's rows in place, with checks to hide and grips to reorder",
            "Library has an Edit button to reorder your libraries or hide ones you don't use",
            "Account > Home rows, hero sources and Hero Playlists now use simple check lists",
            "The account button now sits with the other toolbar buttons and moves with them",
        ]),
        ("1.4.1 (144)", [
            "Redesigned Music to match Apple Music, with sorts, filters and an A to Z index",
            "Download songs, albums and playlists to listen offline",
            "Your Plex Watchlist has a page in Library, and can be the tab next to Home",
            "New Theme Music setting in Account > Home plays a show's theme on its details",
            "## Fixes",
            "Launched away from home, Rivulet no longer waits on your home Plex address",
        ]),
        ("1.4.1 (143)", [
            "## Fixes",
            "Plex playback no longer stops when the server rechecks its bandwidth",
        ]),
        ("1.4.1 (142)", [
            "Music has a refreshed Library and Now Playing, with queue editing and crossfade",
            "Choose Discover or any library for the tab next to Home, in Account > Library",
            "Rivulet reopens on the tab and library you used last",
            "Rivulet is available in Simplified and Traditional Chinese",
            "German covers the newest screens and settings. @DennisR-git",
            "The Dolby Vision setting's HDR10 option now affects only Profile 7 titles",
            "Updated AetherEngine to 7.83.0",
            "## Fixes",
            "Subtitles keep the format you picked, such as SRT, in every subtitle mode",
            "The player's controls stay in place as they fade out",
        ]),
        ("1.4.1 (141)", [
            "Send Diagnostics, in Account > About, sends a report to help fix a bug",
            "## Fixes",
            "Plex videos playing directly no longer stall a few minutes in",
            "Playback that stops by itself now restarts or plays through the server",
            "Auto quality measures fast connections correctly and plays them directly",
        ]),
        ("1.4.1 (140)", [
            "## Fixes",
            "Rivulet no longer crashes at launch when your Plex server connects",
            "Audio and subtitle choices open in a sheet that scrolls",
            "Playback waits longer for a hard drive that is still spinning up",
            "Subtitles set to Off or Forced Only stay set when Closed Captions + SDH is on",
            "A title with a 3D version plays its 2D version first",
            "Live TV guides and playlists that some providers format oddly load again",
            "Plex clips play, and subtitle search works on more Plex servers",
        ]),
        ("1.4.1 (139)", [
            "## Fixes",
            "Plex Live TV and HDHomeRun channels no longer hang when subtitles are on",
            "Subtitle and audio names match the right track on AIOStreams servers",
        ]),
        ("1.4.0 (138)", [
            "Remove from Continue Watching, in a title's menu",
            "Continue Watching refreshes sooner after you watch something",
            "The delete prompt names the show, season and episode",
            "## Fixes",
            "The Home hero no longer shows titles you have deleted or finished",
            "Turning subtitles off in the player returns to your Foreign Audio setting",
        ]),
        ("1.4.0 (137)", [
            "A few new surprises are hiding in Rivulet",
            "## Fixes",
            "Libraries load every time you open them",
        ]),
        ("1.4.0 (135)", [
            "Music for your Plex, Jellyfin and Emby libraries, under Library",
            "Discover adds a hero, For You and Watchlist buttons. @priyanshuppal",
            "The player shows video details, like the Dolby Vision profile",
            "Switch between Jellyfin and Emby users. @DennisR-git",
            "Choose how Dolby Vision Profile 7 plays in Settings",
            "Smoother scrolling at 120 Hz on ProMotion iPhones. @priyanshuppal",
            "On iPad, Library lists your libraries once. @priyanshuppal",
            "Updated AetherEngine to 7.78.0",
            "## Fixes",
            "Libraries no longer stay empty on Browse",
            "Pull to refresh shows below the bar",
        ]),
        ("1.3.1 (134)", [
            "## Fixes",
            "Playback no longer fills gigabytes of storage",
            "Fixed a freeze in the Live TV guide on very large channel lineups",
            "Libraries open on Recommended without having to switch pages",
        ]),
        ("1.3.1 (133)", [
            "New Discover tab with popular, upcoming and top rated titles. @priyanshuppal",
            "Versions lists every copy of a title across all your servers. @nachoferre",
            "Siri and the next-track button play the next episode. @nachoferre",
            "The Live TV tab appears once you add a Live TV source",
            "On iPad, you can drag a library from the sidebar into the top bar",
            "After Start from Beginning, you can skip through the recording all the way to live",
            "Detail pages list each language's audio formats",
            "German covers Watch Together and new settings. @DennisR-git",
        ]),
        ("1.3.1 (132)", [
            "Live TV can start a show from the beginning when Plex is recording it",
            "On iPad, Library in the top bar opens your list of libraries",
            "Libraries you hide from Home stay out of the Home hero",
            "Updated AetherEngine to 7.71.0",
        ]),
        ("1.3.1 (131)", [
            "Plex titles play the original file again instead of a server conversion",
        ]),
        ("1.3.1 (130)", [
            "New: CarPlay. Browse your libraries and play videos on the car's screen",
            "New: Stereo with Subwoofer in Settings, for 2.1 speakers",
            "New: Leave a Tip, in the Account sheet",
            "Show posters show how many episodes you haven't watched",
            "A new launch animation draws the Rivulet R",
            "When a file won't play, Rivulet switches to a server stream or says why",
            "Plex servers on your home network play when your internet is down",
            "Dolby Vision stays on when your preferred audio track isn't the first one. @andreiborisov",
            "What's On no longer freezes on large guides, and shows every channel",
            "Updated AetherEngine to 7.69.0",
        ]),
        ("1.3.1 (129)", [
            "New: Watch Together. Start or join a room and watch in sync with friends",
            "Subtitles follow your Subtitles setting, not a track Plex has selected",
            "Auto quality no longer drops to 720p on a very fast connection",
        ]),
        ("1.3.1 (128)", [
            "Home can show your favorite Live TV channels",
            "Library sorting matches Apple TV, New Episodes included",
            "Libraries remember the Unwatched filter",
            "The Home hero follows the rows you show on Home",
            "Delete shows up again on a remote connection",
            "Plex's dashboard, Tautulli and webhooks show which device is playing",
            "Fixed finding some Plex servers",
            "Updated AetherEngine to 7.66.1",
        ]),
        ("1.3.0 (127)", [
            "Updated AetherEngine to 7.62.1",
            "Fixed watch progress reporting through credits, reloads and episode changes",
            "Photos fixes",
            "French: fixed the Play and Continue Watching labels",
        ]),
        ("1.3.0 (126)", [
            "Video libraries can be browsed by folder",
            "Season tiles show the show's poster and open the show",
            "Faster playback",
            "Artwork stays on your device between launches",
            "Finishing a title adds one play in Plex, not two or three",
            "French is available, and German covers more of the app. @JoschaP",
            "Norwegian Bokmål tracks now match a Norwegian preference. @danieldjupvik",
            "What's New shows every build you missed",
        ]),
        ("1.3.0 (125)", [
            "Photos, with favorites, slideshows, photo info, a map and a memories row",
            "Improved search to find more matches, genres, and people",
            "Cast and crew on a title open their page, with their movies and shows",
            "Subtitle search in the player. Jellyfin and Emby should work (please test)",
            "Plex home profiles now see their own watchlist",
            "Hide libraries from Home in Settings > Library",
            "Direct Play buffers as far ahead as storage allows",
            "Added delete option in more long press menus",
        ]),
        ("1.0.7 (87)", [
            "On a Dolby Vision display, Profile 7 FEL keeps most of its enhancement layer",
            "Play from several Plex servers at once",
            "Filter libraries by genre, decade or unwatched. @DennisR-git",
            "A title's page shows its ratings and Rotten Tomatoes critic reviews",
            "Move subtitles up or down, even into the black bars",
            "Movies split into several files play straight through",
            "A show's page includes the extras for the season you pick",
            "A new At the Credits setting chooses what shows when credits start",
            "Jellyfin trickplay previews show while you scrub",
            "Updated AetherEngine to 7.61.0",
            "Other small changes and fixes",
        ]),
        ("1.0.7 (85)", [
            "Jellyfin and Emby: sign in, browse, play, download and watch Live TV",
            "Libraries open on a Recommended page with a hero",
            "Arrange Home rows, add favorites and playlists, and mix hero sources",
            "Mark favorites on any server, with an optional Favorites page",
            "Runs on Apple silicon Macs, with iPad keyboard and pointer support",
            "Theme videos play behind Jellyfin and Emby titles",
            "Scrubbing shows previews, including on downloads",
            "Rivulet is now available in German and Greek",
            "Shuffle libraries and shows, and delete from long-press menus",
            "Updated AetherEngine to 7.57.0",
            "Other small changes and fixes",
        ]),
        ("1.0.7 (84)", [
            "Continue Watching no longer adds a title to artwork that already shows one",
            "Live TV guides now show film release years and mark new airings from Plex",
            "Home and detail pages now sit on a soft blur of the artwork",
            "Downloads can be paused and show their progress as a Live Activity",
            "At home, Rivulet now prefers your Plex server's local connection",
        ]),
        ("1.0.7 (83)", [
            "iPhone Duo optimization",
        ]),
        ("1.0.7 (82)", [
            "New Tvheadend support in Live TV, with channels, guide and recording",
            "Add Source in Live TV lists Dispatcharr, Tvheadend and Threadfin by name",
            "Live TV channels now start in a few seconds",
            "New Audio Delay control in the player's audio and subtitles menu",
            "New Upscale SD and 720p setting in Playback",
            "Posters now show the edition, such as Director's Cut",
            "Plex's dashboard now shows bandwidth for Direct Play",
            "The player stops and shows the reason when Plex ends your session",
            "New Audio & Subtitles settings in Playback, saved for each Plex profile",
            "Audio tracks are listed by language and format, and audio description tracks are no longer picked on their own",
            "New Chapters list in the player, with a picture for each chapter",
            "The Home hero can show Trending, Continue Watching, Recently Added or your Watchlist",
            "Updated AetherEngine to 7.53.0",
        ]),
        ("1.0.7 (81)", [
            "New video playlists: play, shuffle, add titles, reorder, rename and delete",
            "Each skip marker can now show a button, skip automatically, or stay off",
            "Videos now start in your Plex account's preferred audio language",
            "What's On in Live TV now has a row for each source when you have several",
            "Updated AetherEngine to 7.47.0",
        ]),
        ("1.0.7 (80)", [
            "New App Icon setting in Account, with three new icons by @tresby",
            "Captions now match the system player's size and placement (@tresby)",
            "Live TV now includes every Plex server on your account",
        ]),
        ("1.0.7 (79)", [
            "Every Plex server on your account now shows in Home, Library and Search",
            "Continue Watching is now one row across all your servers, without duplicates",
            "Add Xtream Codes IPTV sources in Live TV settings",
            "Your Plex server's Live TV now shows up automatically",
            "Live TV guide now loads days ahead and stays up to date",
            "Fixed PIN-protected Plex Home profiles not opening",
            "Updated AetherEngine to 7.44.0",
            "Fixed the Plex Live TV guide failing to load on slower servers",
            "Fixed a managed profile briefly showing the owner's library at launch",
            "Fixed libraries not loading when one is missing details",
        ]),
        ("1.0.7 (78)", [
            "Fixed videos and Live TV failing with a security certificate error on some server connections",
            "Fixed the blank Retry button on the playback error card",
            "Plex Live TV channel names no longer repeat the channel number",
        ]),
        ("1.0.6 (77)", [
            "## Decided to give the iOS app some love",
            "Updated design to feel more Apple-esque",
            "Live TV support",
            "Download support",
            "PiP support",
            "Added ability to adjust stream quality",
            "Context menus",
        ]),
    ]

    static func lines(for version: String) -> [String]? {
        entries.first { $0.version == version }?.lines
    }

    static var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// Shown once after an update whose build has notes.
struct IOSWhatsNewSheet: View {
    /// Every build since the last one seen, newest first.
    let versions: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("What's New")
                        .font(.largeTitle.bold())
                    ForEach(versions, id: \.self) { version in
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Version \(version)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            IOSChangelogLines(lines: IOSChangelog.lines(for: version) ?? [])
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 44)
            }
            Button {
                dismiss()
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        // On iPad a sheet is a page otherwise, with the notes at the top and Continue far below.
        .presentationSizing(.form)
    }
}

/// Settings → About → Changelog: every release, newest first.
struct IOSChangelogView: View {
    var body: some View {
        List(IOSChangelog.entries, id: \.version) { entry in
            Section(entry.version) {
                IOSChangelogLines(lines: entry.lines)
                    .padding(.vertical, 4)
            }
        }
        .navigationTitle("Changelog")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct IOSChangelogLines: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("## ") {
                    Text(line.dropFirst(3))
                        .font(.headline)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\u{2022}").foregroundStyle(.tint)
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

