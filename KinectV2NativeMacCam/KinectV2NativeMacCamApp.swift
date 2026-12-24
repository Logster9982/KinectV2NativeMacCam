//
//  KinectV2NativeMacCamApp.swift
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let extensionManager = ExtensionManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        extensionManager.checkOnStartup()
    }
}

@main
struct KinectV2NativeMacCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var controller = KinectController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(controller: controller)
        } label: {
            Image(systemName: controller.isRunning ? "video.fill" : "video.slash")
        }

        Window("Kinect v2 Preview", id: "preview") {
            ContentView(controller: controller)
        }
        .defaultSize(width: 720, height: 460)
    }
}

private struct MenuBarContent: View {
    let controller: KinectController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(controller.statusMessage)

        Divider()

        Button(controller.isRunning ? "Stop Kinect" : "Start Kinect") {
            controller.toggle()
        }
        .disabled(controller.isTransitioning)
        .keyboardShortcut("k")

        Button("Show Preview Window...") {
            openWindow(id: "preview")
            NSApp.activate()
        }

        Divider()

        Button("Quit") {
            controller.quitApp()
        }
        .keyboardShortcut("q")
    }
}

