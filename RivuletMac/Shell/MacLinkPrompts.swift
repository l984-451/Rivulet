// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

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
