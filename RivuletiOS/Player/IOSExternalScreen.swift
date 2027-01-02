// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI
import UIKit

/// The TV or monitor behind Screen Mirroring or a cable. iOS mirrors the device there
/// until the controller puts a window on this scene.
@objc(IOSExternalScreenDelegate)
final class IOSExternalScreenDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        IOSPlaybackController.shared.externalScreenConnected(scene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        IOSPlaybackController.shared.externalScreenDisconnected(scene)
    }
}

/// iOS 27 gives an app the external screen only while a view controller on screen asks for it;
/// iOS 26 reads the scene role in Info.plist.
struct IOSExternalScreenRequest: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var registration: AnyObject?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            guard #available(iOS 27.0, *) else { return }
            let configuration = UISceneConfiguration(name: "External Screen", sessionRole: .windowExternalDisplayNonInteractive)
            configuration.delegateClass = IOSExternalScreenDelegate.self
            registration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: configuration))
        }
    }
}

extension UIApplication {
    /// The app's own windows, without an external screen.
    var appScenes: [UIWindowScene] {
        connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.session.role == .windowApplication }
    }
}

/// The picture and its captions, on the device or on an external screen.
struct IOSPlayerPicture: View {
    @ObservedObject var player: AetherPlayer
    let surface: UIView?
    var osdTop: CGFloat?
    var isExternal = false
    @State private var captionStyle = CaptionAppearance.current()

    var body: some View {
        ZStack {
            IOSPlayerSurface(surface: surface, isExternal: isExternal)
            IOSAetherSubtitleOverlay(
                cues: player.subtitleCues.filter { $0.startTime <= player.sourceTime && $0.endTime >= player.sourceTime },
                nativeCues: player.nativeSubtitleCues,
                style: captionStyle,
                osdTop: osdTop,
                videoSize: player.videoSize,
                fillsScreen: player.fillsScreen
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: CaptionAppearance.changedNotification)) { _ in
            captionStyle = CaptionAppearance.current()
        }
    }
}

/// What the device shows behind the controls while a TV has the picture.
struct IOSPlayingOnTVView: View {
    /// Set for AirPlay, which names the TV.
    var receiver: AirPlayReceiver?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "tv").font(.system(size: 56, weight: .light))
            Text(receiver?.title ?? String(localized: "Playing on TV")).font(.headline)
        }
        .foregroundStyle(.white.opacity(0.6))
        // Above the centred transport controls.
        .offset(y: -140)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .accessibilityElement(children: .combine)
    }
}
