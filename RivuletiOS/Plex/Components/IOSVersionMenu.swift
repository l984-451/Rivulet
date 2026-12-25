// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// Plays one of the title's files, or another copy's, instead of the best one.
struct IOSVersionMenu: View {
    let options: [VersionPicker.Option]
    let subject: MediaItem
    var onOpen: () -> Void = {}
    @Environment(\.plexActions) private var actions

    var body: some View {
        Menu {
            ForEach(Array(zip(options.indices, VersionPicker.rows(for: options))), id: \.0) { index, row in
                Button { pick(options[index]) } label: {
                    // A menu draws a second Text as the item's gray subtitle.
                    Text(verbatim: row.title)
                    if !row.details.isEmpty { Text(verbatim: row.details.joined(separator: "\n")) }
                }
            }
            // Runs as the menu opens. Its closing is never reported (measured on iOS 27.2).
            .onAppear(perform: onOpen)
        } label: {
            Image(systemName: "square.stack.3d.up").frame(width: 22, height: 22)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Version")
    }

    private func pick(_ option: VersionPicker.Option) {
        switch VersionPicker.pick(option, playTarget: nil, shown: subject) {
        case .version(let id): actions.playVersion(subject, id)
        case .item(let copy, let id):
            // The copy carries this page's resume point when that is further in.
            let offset = copy.userState.viewOffset
            actions.playCopy(copy, id, offset > 0 ? offset : nil)
        }
    }
}

/// The hero's version menu, in place from the start so the buttons don't shift; usable once its files are read.
struct IOSHeroVersionMenu: View {
    let item: MediaItem
    let onOpen: () -> Void
    @State private var options: [VersionPicker.Option] = []

    var body: some View {
        IOSVersionMenu(options: options, subject: item, onOpen: onOpen)
            .disabled(options.isEmpty)
            .task { options = await VersionPicker.options(for: item) }
    }
}
