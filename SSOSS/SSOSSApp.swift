//
//  SSOSSApp.swift
//  SSOSS
//
//  Safe Sightings of Signs and Signals.
//

import SwiftUI

@main
struct SSOSSApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
        }
    }
}
