//
//  CMIOSinkSender.swift
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/24/26.
//

import AVFoundation
import CoreMedia
import CoreMediaIO
import Foundation
import os.log

final class CMIOSinkSender {
    // Must match kKinectDeviceUUID in KinectV2CamExtension
    private let targetDeviceUID = "9C4E1B20-7A3D-4E85-B1F2-8D6C3A9E0F41"

    private let lock = NSLock()
    private var deviceID: CMIODeviceID = 0
    private var sinkStreamID: CMIOStreamID = 0
    private var sinkQueue: CMSimpleQueue?
    private var isStarted = false
    private let logger = Logger(subsystem: "L998.KinectV2NativeMacCam", category: "CMIOSinkSender")

    /// Connects to the installed CMIOExtension Sink Stream.
    /// Returns true if ready to accept frames.
    @discardableResult
    func connect() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if isStarted { return true }

        guard let devID = findDeviceID(matchingUID: targetDeviceUID) else {
            logger.error("Virtual camera device \(self.targetDeviceUID, privacy: .public) not found. Is the extension installed and approved?")
            return false
        }

        guard let streamID = findSinkStreamID(for: devID) else {
            logger.error("Sink stream (direction == 0) not found on device \(devID)")
            return false
        }

        // CoreMediaIO requires a non-nil queueAlteredProc callback to return the buffer queue
        var queueUnmanaged: Unmanaged<CMSimpleQueue>?
        let queueStatus = CMIOStreamCopyBufferQueue(
            streamID,
            { _, _, _ in },
            nil,
            &queueUnmanaged
        )
        guard queueStatus == noErr, let queue = queueUnmanaged?.takeRetainedValue() else {
            logger.error("CMIOStreamCopyBufferQueue failed with OSStatus \(queueStatus)")
            return false
        }

        let startStatus = CMIODeviceStartStream(devID, streamID)
        guard startStatus == noErr else {
            logger.error("CMIODeviceStartStream failed with OSStatus \(startStatus)")
            return false
        }

        self.deviceID = devID
        self.sinkStreamID = streamID
        self.sinkQueue = queue
        self.isStarted = true
        logger.info("Connected to CMIO Sink Stream (device=\(devID), stream=\(streamID))")
        return true
    }

    func disconnect() {
        lock.lock()
        defer { lock.unlock() }

        if isStarted && deviceID != 0 && sinkStreamID != 0 {
            CMIODeviceStopStream(deviceID, sinkStreamID)
        }
        isStarted = false
        sinkQueue = nil
        sinkStreamID = 0
        deviceID = 0
    }

    func send(pixelBuffer: CVPixelBuffer) {
        lock.lock()
        guard isStarted, let queue = sinkQueue else {
            lock.unlock()
            return
        }
        lock.unlock()

        // Drop frame cleanly if the extension hasn't popped the previous buffer yet
        guard queue.fullness < 1.0 else { return }

        guard let sampleBuffer = makeSampleBuffer(from: pixelBuffer) else { return }

        let retained = Unmanaged.passRetained(sampleBuffer)
        let status = CMSimpleQueueEnqueue(queue, element: retained.toOpaque())
        if status != noErr {
            retained.release()
        }
    }

    // MARK: - CoreMediaIO Discovery Helpers

    private func findDeviceID(matchingUID uid: String) -> CMIODeviceID? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var dataSize: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return nil }

        let count = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, dataSize, &dataUsed, &devices) == noErr else {
            return nil
        }

        for devID in devices {
            if getDeviceUID(devID) == uid {
                return devID
            }
        }
        return nil
    }

    private func getDeviceUID(_ deviceID: CMIODeviceID) -> String? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var cfUID: Unmanaged<CFString>?
        var dataUsed: UInt32 = 0
        let status = CMIOObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Unmanaged<CFString>?>.size),
            &dataUsed,
            &cfUID
        )
        guard status == noErr else { return nil }
        return cfUID?.takeRetainedValue() as String?
    }

    private func findSinkStreamID(for deviceID: CMIODeviceID) -> CMIOStreamID? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var dataSize: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return nil }

        let count = Int(dataSize) / MemoryLayout<CMIOStreamID>.size
        var streams = [CMIOStreamID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        guard CMIOObjectGetPropertyData(deviceID, &address, 0, nil, dataSize, &dataUsed, &streams) == noErr else {
            return nil
        }

        for streamID in streams {
            var dirAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOStreamPropertyDirection),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            var direction: UInt32 = 1
            var dirUsed: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                streamID,
                &dirAddress,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &dirUsed,
                &direction
            )
            // Direction 0 = output from host into device (CMIOExtension Sink Stream)
            if status == noErr && direction == 0 {
                return streamID
            }
        }
        return nil
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard fmtStatus == noErr, let formatDescription else { return nil }

        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }
}
