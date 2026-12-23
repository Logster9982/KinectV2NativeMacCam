//
//  ContentView.swift
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

import SwiftUI

@Observable
final class KinectController {
    private let bridge = KinectBridge()
    weak var canvasView: SampleBufferCanvasView?

    var isRunning = false
    var statusMessage = "Idle"

    init() {
        bridge.onColorFrame = { [weak self] pixelBuffer in
            // Later, this is where you also enqueue into your CMIO Sink Stream
            self?.canvasView?.enqueue(pixelBuffer)
        }
    }

    func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start() {
        do {
            try bridge.start()
            isRunning = true
            statusMessage = "Streaming 1920×1080 (Metal pipeline active)"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func stop() {
        bridge.stop()
        isRunning = false
        statusMessage = "Stopped"
    }
}

struct ContentView: View {
    @State private var controller = KinectController()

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
                .keyboardShortcut(.space, modifiers: [])
            }
        }
        .padding()
        .onDisappear {
            controller.stop()
        }
    }
}
