//
//  KinectV2CamExtensionProvider.swift
//  KinectV2CamExtension
//
//  Created by Logan A. on 12/23/26.
//

import CoreAudio
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import os.log

// Keep this UUID identical to CMIOSinkSender.swift in the Host App
private let kKinectDeviceUUID = UUID(uuidString: "9C4E1B20-7A3D-4E85-B1F2-8D6C3A9E0F41")!
private let kKinectSourceStreamUUID = UUID(uuidString: "9C4E1B20-7A3D-4E85-B1F2-8D6C3A9E0F42")!
private let kKinectSinkStreamUUID = UUID(uuidString: "9C4E1B20-7A3D-4E85-B1F2-8D6C3A9E0F43")!

private let kFrameWidth: Int32 = 1920
private let kFrameHeight: Int32 = 1080
private let kFrameRate: Int32 = 30

// MARK: - Source Stream (Extension -> Zoom / Photo Booth / OBS)

final class KinectSourceStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private let streamFormat: CMIOExtensionStreamFormat
    private weak var deviceSource: KinectVirtualCameraDevice?
    private var activeFormatIndex: Int = 0

    init(deviceSource: KinectVirtualCameraDevice, format: CMIOExtensionStreamFormat) {
        self.deviceSource = deviceSource
        self.streamFormat = format
        super.init()
        self.stream = CMIOExtensionStream(
            localizedName: "Kinect v2 Video",
            streamID: kKinectSourceStreamUUID,
            direction: .source,
            clockType: .hostTime,
            source: self
        )
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            props.activeFormatIndex = activeFormatIndex
        }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: kFrameRate)
        }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let index = streamProperties.activeFormatIndex {
            activeFormatIndex = index
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        true
    }

    func startStream() throws {
        deviceSource?.viewerDidConnect()
    }

    func stopStream() throws {
        deviceSource?.viewerDidDisconnect()
    }
}

// MARK: - Sink Stream (Host App -> Extension)

final class KinectSinkStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private let streamFormat: CMIOExtensionStreamFormat
    private weak var deviceSource: KinectVirtualCameraDevice?
    private var activeFormatIndex: Int = 0
    private var authorizedClient: CMIOExtensionClient?

    init(deviceSource: KinectVirtualCameraDevice, format: CMIOExtensionStreamFormat) {
        self.deviceSource = deviceSource
        self.streamFormat = format
        super.init()
        self.stream = CMIOExtensionStream(
            localizedName: "Kinect v2 Sink",
            streamID: kKinectSinkStreamUUID,
            direction: .sink,
            clockType: .hostTime,
            source: self
        )
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }

    var availableProperties: Set<CMIOExtensionProperty> {
        [
            .streamActiveFormatIndex,
            .streamFrameDuration,
            .streamSinkBufferQueueSize,
            .streamSinkBuffersRequiredForStartup
        ]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            props.activeFormatIndex = activeFormatIndex
        }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: kFrameRate)
        }
        if properties.contains(.streamSinkBufferQueueSize) {
            props.sinkBufferQueueSize = 1
        }
        if properties.contains(.streamSinkBuffersRequiredForStartup) {
            props.sinkBuffersRequiredForStartup = 1
        }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let index = streamProperties.activeFormatIndex {
            activeFormatIndex = index
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        authorizedClient = client
        return true
    }

    func startStream() throws {
        if let client = authorizedClient {
            deviceSource?.sinkDidStart(client: client)
        }
    }

    func stopStream() throws {
        authorizedClient = nil
        deviceSource?.sinkDidStop()
    }
}

// MARK: - Virtual Device & Frame Pump

final class KinectVirtualCameraDevice: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var sourceStream: KinectSourceStream!
    private var sinkStream: KinectSinkStream!

    private let pumpQueue = DispatchQueue(label: "kinect.cmio.pump", qos: .userInteractive)
    private var pumpTimer: DispatchSourceTimer?
    private var activeViewers: Int = 0
    private var sinkClient: CMIOExtensionClient?
    private var isConsumingSink = false
    private var lastSinkFrameTime: CFAbsoluteTime = 0
    private var lastPlaceholderTime: CFAbsoluteTime = 0

    private var formatDescription: CMVideoFormatDescription!
    private var placeholderPool: CVPixelBufferPool?
    private let logger = Logger(subsystem: "L998.KinectV2NativeMacCam.KinectV2CamExtension", category: "Device")

    init(localizedName: String) {
        super.init()

        self.device = CMIOExtensionDevice(
            localizedName: localizedName,
            deviceID: kKinectDeviceUUID,
            legacyDeviceID: kKinectDeviceUUID.uuidString,
            source: self
        )

        var desc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCVPixelFormatType_32BGRA,
            width: kFrameWidth,
            height: kFrameHeight,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        self.formatDescription = desc!

        let streamFormat = CMIOExtensionStreamFormat(
            formatDescription: formatDescription,
            maxFrameDuration: CMTime(value: 1, timescale: kFrameRate),
            minFrameDuration: CMTime(value: 1, timescale: kFrameRate),
            validFrameDurations: nil
        )

        self.sourceStream = KinectSourceStream(deviceSource: self, format: streamFormat)
        self.sinkStream = KinectSinkStream(deviceSource: self, format: streamFormat)

        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(kFrameWidth),
            kCVPixelBufferHeightKey: Int(kFrameHeight),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, poolAttrs as CFDictionary, &placeholderPool)

        do {
            try device.addStream(sourceStream.stream)
            try device.addStream(sinkStream.stream)
        } catch {
            logger.error("Failed to register CMIO streams: \(error.localizedDescription, privacy: .public)")
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            props.transportType = Int(kAudioDeviceTransportTypeVirtual)
        }
        if properties.contains(.deviceModel) {
            props.model = "Kinect v2 Virtual Camera"
        }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // MARK: - Lifecycle Hooks

    func viewerDidConnect() {
        pumpQueue.async {
            self.activeViewers += 1
            self.updatePumpState()
        }
    }

    func viewerDidDisconnect() {
        pumpQueue.async {
            self.activeViewers = max(0, self.activeViewers - 1)
            self.updatePumpState()
        }
    }

    func sinkDidStart(client: CMIOExtensionClient) {
        pumpQueue.async {
            self.sinkClient = client
            self.updatePumpState()
        }
    }

    func sinkDidStop() {
        pumpQueue.async {
            self.sinkClient = nil
            self.isConsumingSink = false
            self.updatePumpState()
        }
    }

    private func updatePumpState() {
        let shouldRun = (activeViewers > 0) || (sinkClient != nil)
        if shouldRun && pumpTimer == nil {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: pumpQueue)
            // Poll at 60 Hz so 30 fps Kinect frames forward with minimal jitter
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                self?.pumpTick()
            }
            timer.resume()
            pumpTimer = timer
        } else if !shouldRun, let timer = pumpTimer {
            timer.cancel()
            pumpTimer = nil
        }
    }

    private func pumpTick() {
        if let client = sinkClient, !isConsumingSink {
            consumeNextBuffer(from: client)
        }

        // If a video app is open but the Host App hasn't sent a frame recently, emit a dark idle frame
        let now = CFAbsoluteTimeGetCurrent()
        let sinkIsIdle = (now - lastSinkFrameTime) > 1.0
        if activeViewers > 0 && sinkIsIdle && (now - lastPlaceholderTime) >= (1.0 / Double(kFrameRate)) {
            lastPlaceholderTime = now
            sendPlaceholderFrame()
        }
    }

    private func consumeNextBuffer(from client: CMIOExtensionClient) {
        isConsumingSink = true
        sinkStream.stream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, _, discontinuity, hasMore, error in
            guard let self else { return }
            self.pumpQueue.async {
                if let sampleBuffer, error == nil {
                    self.lastSinkFrameTime = CFAbsoluteTimeGetCurrent()
                    if self.activeViewers > 0 {
                        let hostTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                        self.sourceStream.stream.send(
                            sampleBuffer,
                            discontinuity: discontinuity,
                            hostTimeInNanoseconds: hostTime
                        )
                    }
                    if hasMore, let currentClient = self.sinkClient {
                        self.consumeNextBuffer(from: currentClient)
                        return
                    }
                }
                self.isConsumingSink = false
            }
        }
    }

    private func sendPlaceholderFrame() {
        guard let pool = placeholderPool else { return }
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let totalBytes = CVPixelBufferGetBytesPerRow(pixelBuffer) * CVPixelBufferGetHeight(pixelBuffer)
            memset(base, 0x18, totalBytes) // Dark gray slate
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: kFrameRate),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        if CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer {
            sourceStream.stream.send(
                sampleBuffer,
                discontinuity: [],
                hostTimeInNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            )
        }
    }
}

// MARK: - Provider

final class KinectVirtualCameraProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private let deviceSource: KinectVirtualCameraDevice

    init(clientQueue: DispatchQueue?) {
        self.deviceSource = KinectVirtualCameraDevice(localizedName: "Kinect v2 Camera")
        super.init()
        self.provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        try? self.provider.addDevice(self.deviceSource.device)
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> {
        [.providerManufacturer]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            props.manufacturer = "KinectV2NativeMacCam"
        }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}
