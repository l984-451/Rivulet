// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// A List row's content, edited in place as Apple Music's Library: in edit mode (`isOn` set) a check
/// slides in before it and a tap shows or hides the row; the List's grip moves it (`.onMove`).
/// Music's Library, the Library tab and Home's rows all edit this way. The row stays one view in
/// both modes, so entering Edit moves its content instead of crossfading it.
struct IOSEditableRow<Content: View>: View {
    /// Shown or hidden while editing; nil outside edit mode.
    let isOn: Bool?
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 14) {
            if let isOn {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
            content()
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        // Masked off outside edit mode, so a row's own link still opens.
        .gesture(TapGesture().onEnded(toggle), including: isOn == nil ? .subviews : .all)
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
        .accessibilityActions {
            if let isOn { Button(isOn ? "Hide" : "Show", action: toggle) }
        }
        .sensoryFeedback(.selection, trigger: isOn) { old, new in old != nil && new != nil }
    }
}
