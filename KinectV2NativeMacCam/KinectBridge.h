//
//  KinectBridge.h
//  KinectV2NativeMacCam
//
//  Created by Logan A. on 12/23/26.
//

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^KinectFrameHandler)(CVPixelBufferRef pixelBuffer);

NS_SWIFT_SENDABLE
@interface KinectBridge : NSObject

@property (nonatomic, copy, nullable) KinectFrameHandler onColorFrame;

- (BOOL)startWithError:(NSError * _Nullable * _Nullable)error;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
