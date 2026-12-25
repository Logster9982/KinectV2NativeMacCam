//
//  KinectBridge.mm
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

#import "KinectBridge.h"

#include <atomic>
#include <chrono>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>
#include <libfreenect2/libfreenect2.hpp>
#include <libfreenect2/frame_listener_impl.h>
#include <libfreenect2/packet_pipeline.h>

@implementation KinectBridge {
    std::unique_ptr<libfreenect2::Freenect2> _freenect2;
    libfreenect2::Freenect2Device *_device;
    libfreenect2::SyncMultiFrameListener *_listener;
    CVPixelBufferPoolRef _pixelBufferPool;
    std::thread _captureThread;
    std::atomic<bool> _running;
    std::mutex _lifecycleMutex;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _device = nullptr;
        _listener = nullptr;
        _pixelBufferPool = nullptr;
        _running.store(false);
    }
    return self;
}

- (void)dealloc {
    [self stop];
    if (_pixelBufferPool) {
        CVPixelBufferPoolRelease(_pixelBufferPool);
        _pixelBufferPool = nullptr;
    }
}

- (BOOL)setupPixelBufferPoolWithWidth:(size_t)width height:(size_t)height {
    if (_pixelBufferPool) {
        CVPixelBufferPoolRelease(_pixelBufferPool);
        _pixelBufferPool = nullptr;
    }

    NSDictionary *bufferAttributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        // Required for zero-copy IPC into a sandboxed CMIOExtension
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES
    };

    CVReturn status = CVPixelBufferPoolCreate(
        kCFAllocatorDefault,
        NULL,
        (__bridge CFDictionaryRef)bufferAttributes,
        &_pixelBufferPool
    );
    return status == kCVReturnSuccess;
}

- (BOOL)startWithError:(NSError **)error {
    std::lock_guard<std::mutex> lock(_lifecycleMutex);

    if (_running.load()) return YES;

    // Ensure no stale handles survive from a previous partial start
    [self cleanupDevice];

    const int maxAttempts = 3;
    bool sawDevice = false;

    for (int attempt = 1; attempt <= maxAttempts; ++attempt) {
        auto freenect2 = std::make_unique<libfreenect2::Freenect2>();

        if (freenect2->enumerateDevices() == 0) {
            freenect2.reset();
            if (attempt < maxAttempts) {
                std::this_thread::sleep_for(std::chrono::milliseconds(300));
                continue;
            }
            break;
        }

        sawDevice = true;
        std::string serial = freenect2->getDefaultDeviceSerialNumber();

        // Let macOS IOKit finish releasing the temporary handle used during enumeration
        std::this_thread::sleep_for(std::chrono::milliseconds(150));

        libfreenect2::PacketPipeline *pipeline = nullptr;
#ifdef LIBFREENECT2_WITH_METAL_SUPPORT
        pipeline = new libfreenect2::MetalPacketPipeline();
#else
        NSLog(@"Warning: libfreenect2 built without Metal support; falling back to CPU pipeline.");
        pipeline = new libfreenect2::CpuPacketPipeline();
#endif

        // openDevice takes ownership of `pipeline` (including deleting it on failure)
        libfreenect2::Freenect2Device *openedDevice = freenect2->openDevice(serial, pipeline);
        if (openedDevice != nullptr) {
            _freenect2 = std::move(freenect2);
            _device = openedDevice;
            break;
        }

        NSLog(@"[KinectBridge] openDevice attempt %d/%d failed; resetting USB context and retrying...",
              attempt, maxAttempts);

        // Destroy the failed libusb context before sleeping so Darwin releases device state cleanly
        freenect2.reset();

        if (attempt < maxAttempts) {
            std::this_thread::sleep_for(std::chrono::milliseconds(400));
        }
    }

    if (!_device) {
        if (error) {
            if (!sawDevice) {
                *error = [NSError errorWithDomain:@"KinectBridge"
                                             code:1
                                         userInfo:@{NSLocalizedDescriptionKey: @"No Kinect v2 found. Check USB 3.0 and AC power."}];
            } else {
                *error = [NSError errorWithDomain:@"KinectBridge"
                                             code:2
                                         userInfo:@{NSLocalizedDescriptionKey: @"Failed to open Kinect v2 USB interface after 3 attempts."}];
            }
        }
        return NO;
    }

    // Request Color + Depth (required to exercise the Metal depth pipeline)
    int types = libfreenect2::Frame::Color | libfreenect2::Frame::Depth;
    _listener = new libfreenect2::SyncMultiFrameListener(types);
    _device->setColorFrameListener(_listener);
    _device->setIrAndDepthFrameListener(_listener);

    if (![self setupPixelBufferPoolWithWidth:1920 height:1080]) {
        [self cleanupDevice];
        if (error) {
            *error = [NSError errorWithDomain:@"KinectBridge"
                                         code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to create IOSurface CVPixelBufferPool."}];
        }
        return NO;
    }

    if (!_device->start()) {
        [self cleanupDevice];
        if (error) {
            *error = [NSError errorWithDomain:@"KinectBridge"
                                         code:4
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to start Kinect v2 streams."}];
        }
        return NO;
    }

    _running.store(true);
    _captureThread = std::thread([self]() {
        [self captureLoop];
    });
    return YES;
}

- (void)captureLoop {
    while (_running.load()) {
        libfreenect2::FrameMap frames;
        // Use a 100 ms timeout instead of the default 10,000 ms
        if (!_listener->waitForNewFrame(frames, 100)) {
            continue;
        }
        if (_running.load()) {
            @autoreleasepool {
                libfreenect2::Frame *rgb = frames[libfreenect2::Frame::Color];
                if (rgb && rgb->data && self.onColorFrame) {
                    CVPixelBufferRef pixelBuffer = [self createPixelBufferFromColorFrame:rgb];
                    if (pixelBuffer) {
                        self.onColorFrame(pixelBuffer);
                        CVPixelBufferRelease(pixelBuffer);
                    }
                }
            }
        }
        _listener->release(frames);
    }
}

- (nullable CVPixelBufferRef)createPixelBufferFromColorFrame:(libfreenect2::Frame *)frame {
    CVPixelBufferRef pixelBuffer = nullptr;
    if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pixelBufferPool, &pixelBuffer) != kCVReturnSuccess) {
        return nullptr;
    }

    CVPixelBufferLockBaseAddress(pixelBuffer, 0);
    uint8_t *dstBase = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pixelBuffer));
    size_t dstStride = CVPixelBufferGetBytesPerRow(pixelBuffer);
    size_t srcStride = frame->width * 4;
    const uint8_t *srcBase = frame->data;

    const bool isRGBX = (frame->format == libfreenect2::Frame::RGBX);

    for (size_t y = 0; y < frame->height; ++y) {
        const uint8_t *srcRow = srcBase + y * srcStride;
        uint8_t *dstRow = dstBase + y * dstStride;

        if (!isRGBX) {
            // BGRX -> BGRA (copy row; force alpha to 0xFF so CALayer stays opaque)
            std::memcpy(dstRow, srcRow, srcStride);
            for (size_t x = 3; x < srcStride; x += 4) {
                dstRow[x] = 0xFF;
            }
        } else {
            // RGBX -> BGRA
            for (size_t x = 0; x < srcStride; x += 4) {
                dstRow[x + 0] = srcRow[x + 2]; // B
                dstRow[x + 1] = srcRow[x + 1]; // G
                dstRow[x + 2] = srcRow[x + 0]; // R
                dstRow[x + 3] = 0xFF;          // A
            }
        }
    }

    CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);
    return pixelBuffer;
}

- (void)stop {
    std::lock_guard<std::mutex> lock(_lifecycleMutex);

    // 1. Signal the capture loop first while frames are still arriving
    _running.store(false);

    // 2. Join the capture thread before stopping the USB device
    if (_captureThread.joinable()) {
        _captureThread.join();
    }

    // 3. Tear down libfreenect2 / libusb cleanly
    [self cleanupDevice];
}

// Caller must hold _lifecycleMutex
- (void)cleanupDevice {
    if (_device != nullptr) {
        _device->stop();
        _device->close();
        delete _device;
        _device = nullptr;
    }
    if (_listener != nullptr) {
        delete _listener;
        _listener = nullptr;
    }
    // Always destroy Freenect2 (libusb_context) AFTER deleting _device
    _freenect2.reset();
}

@end
