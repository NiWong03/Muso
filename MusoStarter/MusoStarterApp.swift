//
//  MusoStarterApp.swift
//  MusoStarter
//
//  Created by Nicholas Wong on 5/19/26.
//

import SwiftUI
import UIKit
import AppIntents
import GoogleSignIn

final class MusoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadManager.shared.handleBackgroundSessionEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

@main
struct MusoStarterApp: App {
    @UIApplicationDelegateAdaptor(MusoAppDelegate.self) private var appDelegate

    init() {
        AudioSessionManager.configureForPlayback()
        MusoAppShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .onOpenURL { GIDSignIn.sharedInstance.handle($0) }
        }
    }
}
