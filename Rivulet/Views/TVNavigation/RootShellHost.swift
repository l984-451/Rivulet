// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  RootShellHost.swift
//  Rivulet
//
//  SwiftUI seam for the UIKit navigation shell, mounted by TVSidebarView, which
//  still builds each tab's content (see `contentViewController(for:)`).
//

import SwiftUI
import UIKit

/// Hosting controller for one tab's content, so the shell can tell it from a UIKit page.
final class RootShellHostingController: UIHostingController<AnyView> {}

struct RootShellHost: UIViewControllerRepresentable {
    @Binding var selection: SidebarTab
    var interactionBlocked: Bool
    var pillSuppressed: Bool
    /// Bumped to close the sidebar from SwiftUI (after a profile switch).
    var collapseRequest = 0
    /// The profile panel is up (the pill names the user), and the bump that
    /// reopens the sidebar on the profile row when it closes with no switch.
    var profilePanelOpen = false
    var profileRowRequest = 0
    var sections: [ShellSidebarSection]
    let content: (SidebarTab) -> UIViewController
    /// The SwiftUI root of a hosted tab, for refreshing a cached controller.
    let hostedRoot: (SidebarTab) -> AnyView

    func makeUIViewController(context: Context) -> RootShellViewController {
        let shell = RootShellViewController()
        shell.makeContent = content
        shell.onTabChange = { tab in
            // Async: the shell reports intent mid-focus-update; writing the
            // binding synchronously would mutate state during a view update.
            DispatchQueue.main.async { selection = tab }
        }
        shell.updateSections(sections)
        shell.applySelection(selection)
        return shell
    }

    func updateUIViewController(_ shell: RootShellViewController, context: Context) {
        shell.makeContent = content
        shell.refreshContentRoots { tab, host in host.rootView = hostedRoot(tab) }
        shell.interactionBlocked = interactionBlocked
        shell.pillSuppressed = pillSuppressed
        shell.profilePanelOpen = profilePanelOpen
        shell.collapseRequest = collapseRequest
        shell.profileRowRequest = profileRowRequest
        shell.updateSections(sections)
        shell.applySelection(selection)
    }
}
