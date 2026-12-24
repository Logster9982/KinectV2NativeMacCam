//
//  ContentView.swift
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

import AppKit
import AVFoundation
import SwiftUI

@Observable
final class KinectController {
    private let bridge = KinectBridge()
    private let sinkSender = CMIOSinkSender()
    private let bridgeQueue = DispatchQueue(label: "kinect.bridge.lifecycle", qos: .userInitiated)
    weak var canvasView: SampleBufferCanvasView?

    var isRunning = false
    var isTransitioning = false
    var statusMessage = "Idle"
    private var isTerminating = false // <-- Add here

    init() {
        bridge.onColorFrame = { [weak self] pixelBuffer in
            self?.canvasView?.enqueue(pixelBuffer)
            self?.sinkSender.send(pixelBuffer: pixelBuffer)
        }
    }

    func toggle() {
        guard !isTransitioning else { return }
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard !isRunning, !isTransitioning else { return }
        isTransitioning = true
        statusMessage = "Starting Kinect..."

        Task { @MainActor in
            defer { isTransitioning = false }

            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard granted else {
                statusMessage = "Camera permission denied (required to push to CMIO Sink)"
                return
            }

            var sinkReady = sinkSender.connect()
            if !sinkReady {
                try? await Task.sleep(for: .milliseconds(300))
                sinkReady = sinkSender.connect()
            }

            do {
                try await startBridgeAsync()
                isRunning = true
                statusMessage = sinkReady
                    ? "Streaming 1920×1080 to Preview + Kinect v2 Camera"
                    : "Preview only (virtual camera Sink not found — click Install Camera)"
            } catch {
                sinkSender.disconnect()
                statusMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        Task { @MainActor in
            await stopAsync()
        }
    }

    @MainActor
    func stopAsync() async {
        guard isRunning || isTransitioning else { return }

        isRunning = false
        isTransitioning = true
        statusMessage = "Stopping Kinect..."
        sinkSender.disconnect()

        await stopBridgeAsync()

        isTransitioning = false
        statusMessage = "Stopped"
    }

    // <-- Add quitApp() here
    @MainActor
    func quitApp() {
        guard !isTerminating else { return }
        isTerminating = true

        // Hide the preview window immediately so Quit feels instantaneous
        NSApp.windows.forEach { $0.orderOut(nil) }

        if !isRunning && !isTransitioning {
            NSApp.terminate(nil)
            return
        }

        // Hard 2-second ceiling in case libusb ever stalls during exit
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            NSApp.terminate(nil)
        }

        Task { @MainActor in
            await stopAsync()
            NSApp.terminate(nil)
        }
    }

    // MARK: - Background Bridge Helpers

    private func startBridgeAsync() async throws {
        let bridge = self.bridge
        try await withCheckedThrowingContinuation { continuation in
            bridgeQueue.async {
                do {
                    try bridge.start()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stopBridgeAsync() async {
        let bridge = self.bridge
        await withCheckedContinuation { continuation in
            bridgeQueue.async {
                bridge.stop()
                continuation.resume()
            }
        }
    }
}



struct ContentView: View {
    let controller: KinectController

    var body: some View {
        VStack(spacing: 12) {
            SampleBufferDisplayView(controller: controller)
                .frame(minWidth: 640, minHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                Text(controller.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(controller.isRunning ? "Stop Kinect" : "Start Kinect") {
                    controller.toggle()
                }
                .disabled(controller.isTransitioning)
                .keyboardShortcut(.space, modifiers: [])
            }
        }
        .padding()
    }
}
