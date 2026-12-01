// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Settings > Music. Same key as the tvOS Music settings, and it syncs.
struct IOSMusicSettingsView: View {
    @AppStorage(MusicAudioProcessor.loudnessLevelingKey) private var levelsLoudness = false

    var body: some View {
        Form {
            Section {
                Toggle("Loudness Leveling", isOn: $levelsLoudness)
            } footer: {
                Text("Plays every track at the same loudness, using the levels your Plex or Jellyfin server measured. Jellyfin measures them once its music library's LUFS scan is on. Emby measures none.")
            }
        }
        .navigationTitle("Music")
        .navigationBarTitleDisplayMode(.inline)
    }
}
