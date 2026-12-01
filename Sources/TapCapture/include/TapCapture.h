#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Called on the Core Audio IO thread with a mono mix of the tapped audio.
/// Copy the samples out; the buffer is reused on the next callback.
typedef void (^TapSamplesHandler)(const float *samples, NSUInteger frameCount, double sampleRate);

@interface TapOutputDevice : NSObject
@property (nonatomic, copy, readonly) NSString *uid;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) BOOL isDefault;
@property (nonatomic, readonly) NSUInteger outputChannels;
@end

@interface TapCapture : NSObject

/// Every device with output channels (audio interfaces, headphones, HDMI, aggregate devices…).
@property (class, nonatomic, readonly) NSArray<TapOutputDevice *> *outputDevices;

/// Every device with input channels (built-in mic, USB mics, audio interfaces…).
@property (class, nonatomic, readonly) NSArray<TapOutputDevice *> *inputDevices;

/// Calls `handler` on the main queue whenever the system default output device changes.
+ (void)observeDefaultOutputChanges:(dispatch_block_t)handler;

@property (nonatomic, readonly) BOOL running;
@property (nonatomic, readonly) double sampleRate;
@property (nonatomic, readonly) NSUInteger tapChannels;
@property (nonatomic, copy, readonly) NSString *tappedDeviceName;

/// deviceUID nil or empty: tap everything going to the default output (follows the system).
/// deviceUID set: tap everything going to that device, e.g. the interface your DAW plays through.
- (BOOL)startWithDeviceUID:(nullable NSString *)deviceUID
                   handler:(TapSamplesHandler)handler
                     error:(NSError **)error;

/// Capture a microphone / input device directly (no tap). deviceUID nil or empty: default input.
/// Channels are mixed from whichever inputs carry signal, so one mic on input 1 of an
/// 8-input interface isn't diluted by seven silent channels.
- (BOOL)startInputWithDeviceUID:(nullable NSString *)deviceUID
                        handler:(TapSamplesHandler)handler
                          error:(NSError **)error;

- (void)stop;

@end

NS_ASSUME_NONNULL_END
