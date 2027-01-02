// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The Mac release notes, keyed "<CFBundleShortVersionString> (<CFBundleVersion>)", newest first;
/// CI takes the build number from the shared `vX.Y.Z-<build>` tag.
/// A line starting with "## " is a heading; any other line is a bullet.
enum MacChangelog {
    static let entries: [(version: String, lines: [String])] = [
        ("1.5.0 (151)", [
            "Search now understands what you mean. Describe a movie or show in your own words, like the plot, the genre or who's in it, and Rivulet finds it in your library",
            "Redesigned movie and show pages with full-window art and badges. @jhelgert",
            "One search for movies, shows and music, with results across the whole window",
            "Up Next shows the next episode over the credits, with a countdown",
            "AirPlay now fills the whole TV, subtitles included",
            "New welcome screen, and Plex sign-in stays in the app. @jhelgert @priyanshuppal",
            "Links with a TMDB or IMDb id open the title in your library. @jhelgert",
            "Filter your Favorites page to movies or TV shows. @DennisR-git",
            "Continue Watching and title logos show right away when you reopen the app",
            "## Fixes",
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
            "New Before Movies settings turn trailers and pre-rolls on separately",
            "Home shows right away at launch, even before your servers answer",
            "Updated AetherEngine to 7.87.0",
            "## Fixes",
            "Fixed rare freezes while browsing and when theme music plays",
            "Trailers that stream from Plex now play before a movie",
            "Skip works while a trailer or pre-roll is still loading",
            "Play no longer picks a Plex version you deleted",
            "The title on Home's hero always matches its artwork",
            "Rivulet no longer mixes up Plex servers with the same name. @priyanshuppal",
        ]),
        ("1.4.2 (147)", [
            "Search your artists, albums and songs from the top of each music list",
            "Versions list each file's name and details, and Home's hero has them too",
            "The Skip button fades after 8 seconds and stays in the player's controls",
            "Rivulet is available in Russian. @romartobashey",
            "## Fixes",
            "Play on AIOStreams picks the version with your addon subtitles",
            "Up Next plays an episode stored on a sleeping hard drive",
            "A bad sign-in from Plex no longer leaves Home empty until a restart",
            "Continue Watching keeps a show's logo when signs in the art name it",
            "Collections load from older Plex servers",
        ]),
        ("1.4.1 (144)", [
            "Download songs, albums and playlists to listen offline",
            "Your Plex Watchlist has its own page in the sidebar",
            "New Theme Music setting in Settings > Home plays a show's theme on its details",
            "## Fixes",
            "Launched away from home, Rivulet no longer waits on your home Plex address",
        ]),
        ("1.4.1 (143)", [
            "## Fixes",
            "Plex playback no longer stops when the server rechecks its bandwidth",
        ]),
        ("1.4.1 (142)", [
            "Download movies and episodes to watch offline, under Downloads in the sidebar",
            "Rivulet is available in Simplified and Traditional Chinese",
            "German covers the newest screens and settings. @DennisR-git",
            "The Dolby Vision setting's HDR10 option now affects only Profile 7 titles",
            "Updated AetherEngine to 7.83.0",
            "## Fixes",
            "Subtitles keep the format you picked, such as SRT, in every subtitle mode",
        ]),
        ("1.4.1 (141)", [
            "Send Diagnostics, in Settings > General, sends a report to help fix a bug",
            "## Fixes",
            "Plex videos playing directly no longer stall a few minutes in",
            "Playback that stops by itself now restarts or plays through the server",
            "Auto quality measures fast connections correctly and plays them directly",
        ]),
        ("1.4.1 (140)", [
            "## Fixes",
            "Picture in Picture no longer crashes when the next video starts",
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
            "Continue Watching refreshes sooner after you watch something",
            "The delete prompt names the show, season and episode",
            "## Fixes",
            "Discover no longer fails to load on some Macs",
            "The Home hero no longer shows titles you have deleted or finished",
            "Turning subtitles off in the player returns to your Foreign Audio setting",
        ]),
        ("1.4.0 (137)", [
            "A few new surprises are hiding in Rivulet",
        ]),
        ("1.4.0 (135)", [
            "Music for your Plex, Jellyfin and Emby libraries, with media keys",
            "Discover has its own tab, with a hero, For You and Watchlist buttons. @priyanshuppal",
            "The player shows video details, like the Dolby Vision profile",
            "Switch between Jellyfin and Emby users. @DennisR-git",
            "Choose how Dolby Vision Profile 7 plays in Settings",
            "Updated AetherEngine to 7.78.0",
        ]),
        ("1.3.1 (134)", [
            "## Fixes",
            "Playback no longer fills gigabytes of disk space",
            "Libraries open on Recommended without having to switch pages",
        ]),
        ("1.3.1 (133)", [
            "Versions lists every copy of a title across all your servers. @nachoferre",
            "Siri and the next-track key play the next episode. @nachoferre",
            "After Start from Beginning, you can skip through the recording all the way to live",
            "Detail pages list each language's audio formats",
            "German covers Watch Together and new settings. @DennisR-git",
        ]),
        ("1.3.1 (132)", [
            "Swipe the Home hero with your trackpad. @priyanshuppal",
            "Live TV can start a show from the beginning when Plex is recording it",
            "Libraries you hide from Home stay out of the Home hero",
            "Updated AetherEngine to 7.71.0",
        ]),
        ("1.3.1 (131)", [
            "Plex titles play the original file again instead of a server conversion",
        ]),
        ("1.3.1 (130)", [
            "New: Stereo with Subwoofer in Settings > Playback, for 2.1 speakers",
            "New: Leave a Tip, in Settings > General",
            "Show posters show how many episodes you haven't watched",
            "A new launch animation draws the Rivulet R",
            "When a file won't play, Rivulet switches to a server stream or says why",
            "Plex servers on your home network play when your internet is down",
            "Dolby Vision stays on when your preferred audio track isn't the first one. @andreiborisov",
            "What's On no longer freezes on large guides, and shows every channel",
            "Rivulet no longer asks for keychain access over and over",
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
            "Photos, with favorites, slideshows, photo info, a map and a memories row",
            "Improved search to find more matches, genres, and people",
            "Subtitle search in the player. Jellyfin and Emby should work (please test)",
            "Plex home profiles now see their own watchlist",
            "Hidden libraries stay off Home and the hero",
            "Direct Play buffers as far ahead as storage allows",
            "Added delete option in more long press menus",
            "Video libraries can be browsed by folder",
            "Season tiles show the show's poster and open the show",
            "Faster playback, and finishing a title adds one play in Plex",
            "With credits playing out, Up Next's countdown ends when the video does",
            "Artwork stays on your device between launches",
            "French is available, and German covers more of the app. @JoschaP",
        ]),
        ("1.0.0 (1)", [
            "Rivulet now has a native Mac app",
            "Plex, Jellyfin and Emby in one place, with Continue Watching merged across servers",
            "Home, libraries, search, playlists and favorites, with right-click menus on every title",
            "Live TV with a guide and What's On, from Plex, Dispatcharr, Tvheadend, Threadfin, Xtream Codes or any M3U playlist",
            "Pick your audio and subtitle languages, skip intros and credits, and choose a streaming quality",
            "Switch Plex profiles and servers from Settings",
            "Sync settings, servers and Live TV sources with your Apple TV, iPhone and iPad through iCloud",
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

/// Shown once after an update whose build has notes, and from Help > What's New.
struct MacWhatsNewView: View {
    /// Newest first: every build since the last one seen, or one from Help.
    let versions: [String]
    var showsContinue = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What's New").font(.largeTitle.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(versions, id: \.self) { version in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Version \(version)").font(.subheadline).foregroundStyle(.secondary)
                            MacChangelogLines(lines: MacChangelog.lines(for: version) ?? [])
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showsContinue {
                Button("Continue") { dismiss() }.keyboardShortcut(.defaultAction).frame(maxWidth: .infinity)
            }
        }
        .padding(28)
        .frame(width: 440, height: 420)
    }
}

/// Release-note lines: "## " is a heading, anything else a bullet.
struct MacChangelogLines: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("## ") {
                    Text(line.dropFirst(3)).font(.headline).padding(.top, 4)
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
