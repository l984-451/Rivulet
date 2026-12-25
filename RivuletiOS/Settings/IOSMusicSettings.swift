// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Crossfade is local to this device. Loudness leveling syncs across platforms.
struct IOSMusicSettingsView: View {
    @AppStorage(MusicAudioProcessor.crossfadeKey) private var crossfade = CrossfadeDuration.off
    @AppStorage(MusicAudioProcessor.loudnessLevelingKey) private var levelsLoudness = false

    var body: some View {
        Form {
            Section {
                Picker("Crossfade", selection: $crossfade) {
                    ForEach(CrossfadeDuration.allCases, id: \.self) { duration in
                        if duration == .off {
                            Text("Off").tag(duration)
                        } else {
                            Text("\(duration.rawValue) seconds").tag(duration)
                        }
                    }
                }
                .onChange(of: crossfade) { MusicQueue.shared.crossfadeSettingChanged() }
            } header: {
                Text("Song Transitions")
            } footer: {
                Text("Fade out the end of one song as the next fades in. Short songs use a shorter transition.")
            }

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
