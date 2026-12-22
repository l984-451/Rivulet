// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Plays one of the title's files, or another copy's, instead of the best one.
struct MacVersionMenu: View {
    let options: [VersionPicker.Option]
    let subject: MediaItem
    @EnvironmentObject private var playback: MacPlaybackController

    var body: some View {
        Menu {
            ForEach(Array(zip(options.indices, VersionPicker.rows(for: options))), id: \.0) { index, row in
                Button { pick(options[index]) } label: {
                    // A menu draws a second Text as the item's gray subtitle.
                    Text(verbatim: row.title)
                    if !row.details.isEmpty { Text(verbatim: row.details.joined(separator: "\n")) }
                }
            }
        } label: {
            Label("Version", systemImage: "square.stack.3d.up")
        }
        .fixedSize()
        .help("Play a different version")
    }

    private func pick(_ option: VersionPicker.Option) {
        switch VersionPicker.pick(option, playTarget: nil, shown: subject) {
        case .version(let id): playback.play(subject, sourceID: id)
        case .item(let copy, let id):
            // The copy carries this page's resume point when that is further in.
            let offset = copy.userState.viewOffset
            playback.play(copy, sourceID: id, startOffset: offset > 0 ? offset : nil)
        }
    }
}

/// The hero's version menu, in place from the start so the buttons don't shift; usable once its files are read.
struct MacHeroVersionMenu: View {
    let item: MediaItem
    @State private var options: [VersionPicker.Option] = []

    var body: some View {
        MacVersionMenu(options: options, subject: item)
            .disabled(options.isEmpty)
            .task(id: item.ref) {
                options = []
                let found = await VersionPicker.options(for: item)
                if !Task.isCancelled { options = found }
            }
    }
}
