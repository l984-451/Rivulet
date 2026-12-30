// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// Opens `rivulet://` links: holds one until a profile is entered and a server is there to ask, then
/// plays it or hands its item to `show`. Port of MacRootView's.
struct IOSLinkHost: ViewModifier {
    /// Clears any sheet, so a page or an alert is not left behind it.
    let arrived: () -> Void
    let show: (MediaItem) -> Void
    @EnvironmentObject private var plex: PlexSession
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var profiles = PlexUserProfileManager.shared
    @State private var pending: RivuletLink?
    @State private var choice: LinkChoice?
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                guard let link = RivuletLink(url: url) else { return }
                arrived()
                // An older link's question must not answer for this one.
                choice = nil
                problem = nil
                pending = link
            }
            .task(id: deliveryKey) { await deliver() }
            .linkPrompts(choice: $choice, problem: $problem, open: open)
    }

    /// Changes when a link arrives or something it waits on (profile, servers) does.
    private var deliveryKey: String {
        "\(pending?.url?.absoluteString ?? "")|\(profiles.needsProfileSelection)|\(browse.hasServers)|\(browse.sessionGeneration)"
    }

    private func deliver() async {
        guard let link = pending, !profiles.needsProfileSelection else { return }
        guard !browse.allProviders.isEmpty else {
            // Signed out there is nothing to wait for: holding it would fire at the next sign-in.
            if !plex.isConfigured { pending = nil }
            return
        }
        let outcome = await RivuletLinkResolver.resolve(link, in: browse, plex: plex)
        // The key changed while fetching (profile prompt, switch): the new task fetches again.
        guard !Task.isCancelled else { return }
        pending = nil
        switch outcome {
        case .found(let item):
            open(item, for: link)
        case .several(let copies):
            choice = LinkChoice(link: link, copies: copies)
        case .notFound:
            DiagLog.notice(.deepLink, "Link found nothing")
            problem = String(localized: "Rivulet couldn't find this title on your servers.")
        case .unknownServer:
            DiagLog.notice(.deepLink, "Link names a server not signed in")
            problem = String(localized: "You aren't signed in to the server in this link.")
        }
    }

    private func open(_ item: MediaItem, for link: RivuletLink) {
        switch link.action {
        case .play: IOSPlaybackController.shared.play(item, startOffset: link.startOffset)
        case .detail:
            IOSPlaybackController.shared.close()
            show(item)
        }
    }
}

/// A link's title is on several servers: which copy to open.
struct LinkChoice {
    let link: RivuletLink
    let copies: [RivuletLinkResolver.Copy]
}

extension View {
    /// Asks which server's copy to open, and says why a link opened nothing.
    func linkPrompts(choice: Binding<LinkChoice?>, problem: Binding<String?>,
                     open: @escaping (MediaItem, RivuletLink) -> Void) -> some View {
        alert("Choose a Server", isPresented: Binding(get: { choice.wrappedValue != nil }, set: { if !$0 { choice.wrappedValue = nil } }),
              presenting: choice.wrappedValue) { choice in
            ForEach(choice.copies) { copy in
                Button { open(copy.item, choice.link) } label: { Text(verbatim: copy.server.name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text("“\(choice.copies.first?.item.title ?? "")” is on more than one server.")
        }
        .alert("Couldn't Open Link", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } }),
               presenting: problem.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: $0) }
    }
}
