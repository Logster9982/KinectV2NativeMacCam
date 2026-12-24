//
//  ExtensionManager.swift
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

import AppKit
import Foundation
import OSLog
import SystemExtensions

final class ExtensionManager: NSObject, OSSystemExtensionRequestDelegate {
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "L998.KinectV2NativeMacCam",
        category: "SystemExtension"
    )
    private var hasCheckedStartup = false

    private var extensionIdentifier: String {
        guard let hostID = Bundle.main.bundleIdentifier else {
            fatalError("Host app is missing a bundle identifier.")
        }
        return "\(hostID).KinectV2CamExtension"
    }

    private var bundledExtensionVersion: String? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/\(extensionIdentifier).systemextension")
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Call once at app launch. Does nothing if the extension is already active and up to date.
    func checkOnStartup() {
        guard !hasCheckedStartup else { return }
        hasCheckedStartup = true

        let request = OSSystemExtensionRequest.propertiesRequest(
            forExtensionWithIdentifier: extensionIdentifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    private func activate() {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: extensionIdentifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    private func promptToInstall(awaitingApproval: Bool) {
        NSApp.activate()

        let alert = NSAlert()
        alert.alertStyle = .informational
        if awaitingApproval {
            alert.messageText = "Approve Kinect v2 Virtual Camera"
            alert.informativeText = "The virtual camera extension needs approval. Please enable it in System Settings → General → Login Items & Extensions → Camera Extensions."
            alert.addButton(withTitle: "Open Prompt")
            alert.addButton(withTitle: "Not Now")
        } else {
            alert.messageText = "Install Kinect v2 Virtual Camera?"
            alert.informativeText = "The Kinect v2 Camera Extension isn't installed yet."
            alert.addButton(withTitle: "Install")
            alert.addButton(withTitle: "Not Now")
        }

        if alert.runModal() == .alertFirstButtonReturn {
            activate()
        }
    }

    // MARK: - OSSystemExtensionRequestDelegate

    func request(
        _ request: OSSystemExtensionRequest,
        foundProperties properties: [OSSystemExtensionProperties]
    ) {
        // 1. Already installed and enabled
        if let active = properties.first(where: { $0.isEnabled && !$0.isUninstalling }) {
            if let bundled = bundledExtensionVersion, active.bundleVersion != bundled {
                logger.info("Upgrading camera extension from build \(active.bundleVersion, privacy: .public) to \(bundled, privacy: .public)")
                activate()
            } else {
                logger.info("Camera extension already active (build \(active.bundleVersion, privacy: .public)).")
            }
            return
        }

        // 2. Installed, waiting on user approval in System Settings
        if properties.contains(where: { $0.isAwaitingUserApproval && !$0.isUninstalling }) {
            promptToInstall(awaitingApproval: true)
            return
        }

        // 3. Not installed yet
        promptToInstall(awaitingApproval: false)
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        logger.info("Waiting for user approval in System Settings.")
    }

    func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        logger.info("Extension request finished with result: \(result.rawValue)")
        if result == .willCompleteAfterReboot {
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Restart Required"
            alert.informativeText = "The Kinect v2 Virtual Camera update will finish activating after you restart your Mac."
            alert.runModal()
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        logger.error("Extension request failed: \(error.localizedDescription, privacy: .public)")
        let nsError = error as NSError
        // Ignore silent cancellation
        if nsError.domain == OSSystemExtensionErrorDomain,
           nsError.code == OSSystemExtensionError.requestCanceled.rawValue {
            return
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Camera Extension Error"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
