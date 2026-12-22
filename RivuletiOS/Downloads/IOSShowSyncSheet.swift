// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Sync Show: how many of a show's next episodes stay downloaded. Nothing changes until Start Sync or Done.
struct IOSShowSyncSheet: View {
    let show: MediaItem
    /// The sync being changed, nil for a new one.
    let sync: ShowSync?
    @ObservedObject private var center = ShowSyncCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isOn: Bool
    @State private var count: Int?
    @State private var quality: StreamingQuality
    @State private var removesWatched: Bool
    @State private var available: [MediaItem]?
    @State private var loadFailed = false
    @State private var confirmingAll = false
    @State private var saveFailed = false

    init(show: MediaItem, sync: ShowSync?) {
        self.show = show
        self.sync = sync
        let preferred = UserDefaults.standard.string(forKey: DownloadCenter.qualityKey).flatMap(StreamingQuality.init(rawValue:))
        // On for a new sync too: that is what opened the sheet, and nothing starts before Done.
        _isOn = State(initialValue: true)
        _count = State(initialValue: sync.map(\.count) ?? ShowSync.defaultCount)
        _quality = State(initialValue: sync.flatMap { StreamingQuality(rawValue: $0.quality) } ?? preferred ?? .original)
        _removesWatched = State(initialValue: sync?.removesWatched ?? false)
    }

    private var isPlex: Bool { MediaProviderKind(providerID: show.ref.providerID) == .plex }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(show.title).font(.headline)
                        status.font(.subheadline).foregroundStyle(.secondary)
                    }
                    Toggle("Sync This Show", isOn: $isOn)
                } footer: {
                    if sync != nil {
                        Text("Turning this off keeps the episodes already downloaded.")
                    }
                }
                if isOn {
                    Section {
                        Picker("Keep Downloaded", selection: $count) {
                            ForEach(ShowSync.countChoices, id: \.self) { Text(ShowSync.label(count: $0)).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("Keep Downloaded")
                    } footer: {
                        Text("When you finish an episode, the next unwatched one downloads automatically. Covers all seasons and new episodes.")
                    }
                    Section {
                        if isPlex {
                            Picker("Quality", selection: $quality) {
                                ForEach(DownloadCenter.qualityChoices, id: \.self) { Text($0.label).tag($0) }
                            }
                        } else {
                            LabeledContent("Quality", value: StreamingQuality.original.label)
                        }
                    } footer: {
                        if isPlex {
                            Text("Original is the full-size file. Smaller sizes save space. Episodes already downloaded don't change.")
                        } else {
                            Text("Only Plex converts. Jellyfin and Emby always download the original file.")
                        }
                    }
                    Section {
                        Toggle("Remove Watched Episodes", isOn: $removesWatched)
                    } footer: {
                        Text("Deletes a synced episode about 24 hours after you finish it. If Rivulet isn't running then, it's deleted the next time you open the app.")
                    }
                }
            }
            .navigationTitle("Sync Show")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sync == nil && isOn ? "Start Sync" : "Done", action: done)
                        .confirmationDialog(confirmTitle, isPresented: $confirmingAll, titleVisibility: .visible) {
                            Button("Keep All Unwatched", action: save)
                        } message: {
                            Text("This can use a lot of storage.")
                        }
                }
            }
            .alert("Couldn't Sync Show", isPresented: $saveFailed) {
                Button("OK") {}
            } message: {
                Text(MediaProviderError.unreachable.localizedDescription)
            }
        }
        .task {
            do { available = try await center.available(for: show, sync: sync) } catch { loadFailed = true }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let available {
            if let next = available.first {
                let unwatched = String(localized: "\(available.count) unwatched")
                Text([next.episodeCode, unwatched].compactMap { $0 }.joined(separator: " · "))
            } else {
                Text("Nothing unwatched. New episodes download when they arrive.")
            }
        } else if loadFailed {
            Text("Can't reach the server. Sync continues when it's back.")
        } else {
            Text("Loading…")
        }
    }

    private var confirmTitle: String {
        available.map { String(localized: "Keep all \($0.count) unwatched episodes downloaded?") }
            ?? String(localized: "Keep every unwatched episode downloaded?")
    }

    private func done() {
        guard isOn else {
            if let sync { center.stop(sync) }
            return dismiss()
        }
        // Asked once: not again for a sync that already keeps them all.
        let alreadyAll = sync.map { $0.count == nil } ?? false
        if count == nil, !alreadyAll, (available?.count ?? .max) > 10 {
            confirmingAll = true
        } else {
            save()
        }
    }

    private func save() {
        if center.save(show, replacing: sync, count: count, quality: isPlex ? quality : .original, removesWatched: removesWatched) {
            dismiss()
        } else {
            saveFailed = true
        }
    }
}

/// A synced show in Downloads, listed even with no episode on the device. Delete on swipe stops its sync.
struct IOSShowSyncRow: View {
    let sync: ShowSync
    let open: () -> Void
    @ObservedObject private var center = ShowSyncCenter.shared
    /// Observed for the records' progress.
    @EnvironmentObject private var downloads: DownloadCenter
    @State private var confirmingDelete = false

    private var status: String {
        let records = center.records(of: sync)
        let completed = records.filter { $0.state == .completed }
        let watched = completed.filter { sync.finishedAt[$0.id] != nil }.count
        let ready = completed.count - watched
        let failed = records.filter { if case .failed = $0.state { true } else { false } }.count
        let active = records.count - completed.count - failed
        let counts = [
            ready > 0 ? String(localized: "\(ready) downloaded") : nil,
            watched > 0 ? String(localized: "\(watched) watched") : nil,
            active > 0 ? String(localized: "\(active) on the way") : nil,
            failed > 0 ? String(localized: "\(failed) failed") : nil,
        ].compactMap { $0 }
        if !counts.isEmpty {
            let bytes = completed.reduce(0) { $0 + $1.receivedBytes }
            let size = bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil
            return [counts.joined(separator: ", "), size].compactMap { $0 }.joined(separator: " · ")
        }
        return if sync.isCaughtUp {
            String(localized: "Waiting for new episodes")
        } else {
            String(localized: "No episodes downloaded")
        }
    }

    var body: some View {
        Button(action: open) { label }
            .buttonStyle(.plain)
            .swipeActions {
                // Not a destructive role: that would take the row away before the answer.
                Button("Delete", systemImage: "trash") { confirmingDelete = true }
                    .tint(.red)
            }
            .confirmationDialog("Stop syncing \(sync.show.title)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Stop and Delete Episodes", role: .destructive) { center.stop(sync, deletingEpisodes: true) }
                Button("Stop and Keep Episodes") { center.stop(sync) }
            }
    }

    private var label: some View {
        HStack(spacing: 14) {
            IOSPlexImage(url: sync.posterFileName.map { DownloadTransfer.directory.appending(path: $0) })
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(sync.show.title).font(.body.weight(.semibold)).lineLimit(2)
                Group {
                    Text(ShowSync.label(count: sync.count))
                    Text(status).monospacedDigit()
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows its episodes")
    }
}

/// A synced show's page in Downloads: how it syncs, then every episode on the device or on its way.
struct IOSSyncedShowView: View {
    let syncID: String
    let title: String
    @ObservedObject private var center = ShowSyncCenter.shared
    /// Observed for the records' progress.
    @EnvironmentObject private var downloads: DownloadCenter
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ShowSync?

    private var sync: ShowSync? { center.visibleSyncs.first { $0.id == syncID } }

    var body: some View {
        let sync = sync
        let records = (sync.map(center.records) ?? []).sorted {
            ($0.item.seasonNumber ?? 0, $0.item.episodeNumber ?? 0) < ($1.item.seasonNumber ?? 0, $1.item.episodeNumber ?? 0)
        }
        let watched = records.filter { sync?.finishedAt[$0.id] != nil }
        let seasons = Dictionary(grouping: records.filter { sync?.finishedAt[$0.id] == nil }) { $0.item.seasonNumber ?? 0 }
        List {
            if let sync {
                Section {
                    Button { editing = sync } label: { settings(sync) }
                        .buttonStyle(.plain)
                } footer: {
                    if sync.isCaughtUp, sync.count != nil, !seasons.isEmpty {
                        Text("That's every unwatched episode for now. New ones download when they arrive.")
                    }
                }
                ForEach(seasons.keys.sorted(), id: \.self) { season in
                    Section(season == 0 ? String(localized: "Specials") : String(localized: "Season \(season)")) {
                        ForEach(seasons[season] ?? []) { IOSDownloadRecordButton(record: $0) }
                    }
                }
                if !watched.isEmpty {
                    Section {
                        ForEach(watched) { IOSDownloadRecordButton(record: $0) }
                    } header: {
                        Text("Watched")
                    } footer: {
                        if sync.removesWatched { Text("Deleted about 24 hours after you finish them.") }
                    }
                }
                if records.isEmpty {
                    Section {
                        Text(sync.isCaughtUp ? "Waiting for new episodes" : "No episodes downloaded").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $editing) { IOSShowSyncSheet(show: $0.show, sync: $0) }
        // Stopped: its episodes are back in the Downloads list.
        .onChange(of: sync == nil) { _, gone in if gone { dismiss() } }
    }

    private func settings(_ sync: ShowSync) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sync Settings")
                Text([ShowSync.label(count: sync.count), StreamingQuality(rawValue: sync.quality)?.label]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Sync Show for a show, or for an episode's or season's show. Absent where the show isn't known.
struct IOSShowSyncButton: View {
    let item: MediaItem
    @ObservedObject private var center = ShowSyncCenter.shared
    @EnvironmentObject private var browse: BrowseStore
    @Environment(\.plexActions) private var actions

    var body: some View {
        if let show = item.kind == .show ? item : item.showStub, browse.canDownload(show) {
            Button(center.sync(for: show.ref).map { String(localized: "Syncing: \(ShowSync.label(count: $0.count))") }
                       ?? String(localized: "Sync Show"),
                   systemImage: "arrow.triangle.2.circlepath") { actions.syncShow(show) }
        }
    }
}

extension ShowSync {
    static func label(count: Int?) -> String {
        count.map { String(localized: "Next \($0) Unwatched") } ?? String(localized: "All Unwatched")
    }
}
