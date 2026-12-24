#import "DeviceSettings.h"

// A few third-party AVFoundation providers reject settings by raising an
// Objective-C exception. Keep the exception inside this narrow driver boundary.
NSString *FlowSelectFormat(AVCaptureDevice *device, AVCaptureDeviceFormat *format, CMTime duration) {
    @try {
        device.activeFormat = format;
        if (CMTIME_IS_NUMERIC(duration)) {
            device.activeVideoMinFrameDuration = duration;
            device.activeVideoMaxFrameDuration = duration;
        }
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}
NSString *FlowSelectOutput(AVCaptureVideoDataOutput *out, OSType pixel) {
    @try {
        if (!pixel) {
            out.videoSettings = nil;
        } else {
            out.videoSettings = @{(NSString *)kCVPixelBufferPixelFormatTypeKey: @(pixel),
                                  (NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
                                  (NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}};
        }
        return nil;
    } @catch (NSException *exception) {
        if (pixel) {
            @try {
                out.videoSettings = @{(NSString *)kCVPixelBufferPixelFormatTypeKey: @(pixel)};
                return nil;
            } @catch (NSException *previous) {
                return previous.reason ?: previous.name;
            }
        }
        return exception.reason ?: exception.name;
    }
}
