#import <AVFoundation/AVFoundation.h>
NS_ASSUME_NONNULL_BEGIN
NSString * _Nullable FlowSelectFormat(AVCaptureDevice *device, AVCaptureDeviceFormat *format, CMTime frameDuration);
NSString * _Nullable FlowSelectOutput(AVCaptureVideoDataOutput *output, OSType pixel);
NS_ASSUME_NONNULL_END
