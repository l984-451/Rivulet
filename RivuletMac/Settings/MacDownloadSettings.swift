// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Settings > Downloads: quality, metered networks, storage and Delete All.
/// Parity source: IOSDownloadSettingsView (RivuletiOS/Settings/IOSSettingsPages.swift).
struct MacDownloadSettingsView: View {
    @AppStorage(DownloadCenter.qualityKey) private var quality = StreamingQuality.original
    @AppStorage(DownloadTransfer.cellularKey) private var overCellular = false
    @ObservedObject private var downloads = DownloadCenter.shared
    @State private var confirmingDeleteAll = false

    var body: some View {
        Form {
            Section {
                Picker("Download Quality", selection: $quality) {
                    ForEach(DownloadCenter.qualityChoices, id: \.self) { Text($0.label).tag($0) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Original saves the file as it is on the server. Smaller sizes are converted by the server first, and a size at or above the file's own downloads the Original.")
                    Text("Only Plex converts. Jellyfin and Emby always download the original file.")
                }
            }

            Section {
                Toggle("Download over Cellular", isOn: $overCellular)
            } footer: {
                Text("When off, downloads wait for Wi-Fi on cellular, a personal hotspot or Low Data Mode.")
            }

            Section {
                LabeledContent("Storage Used",
                               value: ByteCountFormatter.string(fromByteCount: downloads.storageUsed, countStyle: .file))
                Button("Delete All Downloads", role: .destructive) { confirmingDeleteAll = true }
                    .disabled(downloads.deleteAllRemovesEverything ? downloads.records.isEmpty : downloads.visibleRecords.isEmpty)
                    .confirmationDialog("Delete all downloads?", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
                        Button("Delete All Downloads", role: .destructive) { downloads.deleteAll() }
                    } message: {
                        if downloads.deleteAllRemovesEverything {
                            Text("Every download on this device is removed, for every profile.")
                        }
                    }
            }
        }
        .formStyle(.grouped)
    }
}
