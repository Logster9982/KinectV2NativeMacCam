//
//  KinectBridge.mm
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

#import "KinectBridge.h"

#include <atomic>
#include <cstring>
#include <thread>
#include <libfreenect2/libfreenect2.hpp>
#include <libfreenect2/frame_listener_impl.h>
#include <libfreenect2/packet_pipeline.h>

@implementation KinectBridge {
    libfreenect2::Freenect2 _freenect2;
    libfreenect2::Freenect2Device *_device;
    libfreenect2::SyncMultiFrameListener *_listener;
    CVPixelBufferPoolRef _pixelBufferPool;
    std::thread _captureThread;
    std::atomic<bool> _running;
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
        // Required later for zero-copy IPC into a sandboxed CMIOExtension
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
    if (_running.load()) return YES;

    if (_freenect2.enumerateDevices() == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"KinectBridge"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"No Kinect v2 found. Check USB 3.0 and AC power."}];
        }
        return NO;
    }

    std::string serial = _freenect2.getDefaultDeviceSerialNumber();
    libfreenect2::PacketPipeline *pipeline = nullptr;

#ifdef LIBFREENECT2_WITH_METAL_SUPPORT
    pipeline = new libfreenect2::MetalPacketPipeline();
#else
    NSLog(@"Warning: libfreenect2 built without Metal support; falling back to CPU pipeline.");
    pipeline = new libfreenect2::CpuPacketPipeline();
#endif

    // openDevice takes ownership of `pipeline`
    _device = _freenect2.openDevice(serial, pipeline);
    if (!_device) {
        if (error) {
            *error = [NSError errorWithDomain:@"KinectBridge"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to open Kinect v2 USB interface."}];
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
    libfreenect2::FrameMap frames;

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
    // 1. Signal the capture loop first while frames are still arriving
    _running.store(false);

    // 2. Join the capture thread before stopping the USB device
    if (_captureThread.joinable()) {
        _captureThread.join();
    }

    // 3. Now tear down libfreenect2 / libusb cleanly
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
}


- (void)cleanupDevice {
    if (_device) {
        _device->stop();
        _device->close();
        delete _device;
        _device = nullptr;
    }
    if (_listener) {
        delete _listener;
        _listener = nullptr;
    }
}

@end
