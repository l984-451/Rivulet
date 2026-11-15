// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Seerr on the Mac: the detail page's Request button, the search Request row, and the Seerr
// sheet in Settings > Account. Port of RivuletiOS/Seerr/IOSSeerrViews.swift; the state and the
// requests live in `SeerrRequestModel` and `SeerrCatalog` (RivuletCore).

import SwiftUI

/// The detail page's Request button, in Play's place, for a title not in the library.
struct MacSeerrRequestButton: View {
    @ObservedObject var model: SeerrRequestModel

    var body: some View {
        Group {
            if !model.canRequest {
                Button {} label: { label }
                    .disabled(true)
            } else if model.loadFailed {
                Button { Task { await model.request() } } label: { label }
            } else if model.kind == .movie {
                if let qualities = model.qualityChoices {
                    Menu { qualityButtons(qualities, seasons: nil) } label: { label }
                        .fixedSize()
                } else {
                    Button { Task { await model.request() } } label: { label }
                }
            } else {
                Menu { seasonChoices } label: { label }
                    .fixedSize()
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.isRequesting || !model.isLoaded)
        .alert("Requested", isPresented: $model.pendingApproval) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your request is waiting for approval in Seerr.")
        }
        .alert("Couldn’t Request", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.error ?? "")
        }
    }

    private var label: some View {
        HStack(spacing: 8) {
            if model.isRequesting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.state.symbolName)
            }
            Text(model.state.badge ?? String(localized: "Request"))
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var seasonChoices: some View {
        if model.requestableSeasons.count > 1 {
            choice(String(localized: "Request All Seasons"), seasons: nil)
            Divider()
        }
        ForEach(model.seasons, id: \.number) { season in
            if season.availability.canRequest {
                choice(SeerrRequestModel.label(for: season), seasons: [season.number])
            } else {
                Button {} label: {
                    Label(SeerrRequestModel.label(for: season), systemImage: season.availability.symbolName)
                }
                .disabled(true)
            }
        }
    }

    @ViewBuilder
    private func choice(_ title: String, seasons: [Int]?) -> some View {
        if let qualities = model.qualityChoices {
            Menu(title) { qualityButtons(qualities, seasons: seasons) }
        } else {
            Button(title) { Task { await model.request(seasons: seasons) } }
        }
    }

    private func qualityButtons(_ qualities: [SeerrQualityOption], seasons: [Int]?) -> some View {
        ForEach(Array(qualities.enumerated()), id: \.offset) { _, quality in
            Button(quality.title, systemImage: quality.is4K ? "4k.tv" : "tv") {
                Task { await model.request(seasons: seasons, quality: quality) }
            }
        }
    }
}

/// A Seerr search result: poster, title, kind and year, and its state when already on its way.
struct MacSeerrSearchRow: View {
    let title: SeerrTitle
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            MacItemArtwork(item: title.mediaItem, kind: .poster, width: 54, aspectRatio: 2 / 3)
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 54)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title.title).lineLimit(2)
                Text(verbatim: title.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let badge = title.availability.badge {
                Label(badge, systemImage: title.availability.symbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(hovering ? 0.6 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Settings > Account > Seerr: the server address and credentials.
struct MacSeerrSettingsSheet: View {
    @State private var draft = SeerrSettings.saved
    @State private var checking = false
    @State private var result: (message: String, isError: Bool)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Seerr").font(.title2.bold())
            Form {
                TextField("Server Address", text: $draft.address, prompt: Text(verbatim: "192.168.1.10:5055"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                SeerrSignInFields(draft: $draft)
            }
            if let result {
                Label {
                    Text(verbatim: result.message)
                } icon: {
                    Image(systemName: result.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                }
                .font(.callout)
                .foregroundStyle(result.isError ? .red : .green)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if SeerrSettings.isConfigured || !draft.address.isEmpty || !draft.apiKey.isEmpty {
                    SeerrRemovalButton(draft: $draft, keepAddress: false) { dismiss() }
                }
                Spacer()
                Button {
                    Task { await check() }
                } label: {
                    HStack(spacing: 6) {
                        if checking { ProgressView().controlSize(.small) }
                        Text("Check Connection")
                    }
                }
                .disabled(checking)
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    do {
                        if draft.credentials != nil { try SeerrSettings.save(draft) }
                        dismiss()
                    } catch {
                        result = (error.localizedDescription, true)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func check() async {
        guard let credentials = draft.credentials else {
            result = (String(localized: "Enter the server address, then sign in or add an API key."), true)
            return
        }
        let client = SeerrClient(base: credentials.base, credential: credentials.credential)
        checking = true
        defer { checking = false }
        do {
            let info = try await client.check()
            result = (String(localized: "Seerr \(info.version), signed in as \(info.user). Search now shows titles you can request."), false)
        } catch is CancellationError {
            return
        } catch {
            result = (error.localizedDescription, true)
        }
    }
}
