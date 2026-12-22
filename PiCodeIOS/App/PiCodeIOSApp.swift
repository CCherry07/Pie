//
//  PiCodeIOSApp.swift
//  PiCodeIOS
//
//  Native iOS / iPadOS remote client for Pie powered by `PieCore` and `pi-daemon`.
//

import PieCore
import SwiftUI

@main
struct PiCodeIOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = IOSAppModel()

    var body: some Scene {
        WindowGroup {
            IOSRootView(model: model)
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    model.handleScenePhaseChange(newPhase)
                }
                .task {
                    await model.bootstrap()
                }
        }
    }
}
