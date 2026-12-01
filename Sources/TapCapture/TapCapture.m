#import "TapCapture.h"
#import <CoreAudio/CoreAudio.h>
#if __has_include(<CoreAudio/AudioHardwareTapping.h>)
#import <CoreAudio/AudioHardwareTapping.h>
#endif
#if __has_include(<CoreAudio/CATapDescription.h>)
#import <CoreAudio/CATapDescription.h>
#endif
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static NSString *const TapErrorDomain = @"LiveSubs.TapCapture";

static NSError *TapError(OSStatus status, NSString *what) {
    NSString *msg = status == 0 ? what : [NSString stringWithFormat:@"%@ (OSStatus %d)", what, (int)status];
    return [NSError errorWithDomain:TapErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static AudioObjectPropertyAddress Addr(AudioObjectPropertySelector sel, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = { sel, scope, kAudioObjectPropertyElementMain };
    return a;
}

static NSString *StringProperty(AudioObjectID obj, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress a = Addr(sel, kAudioObjectPropertyScopeGlobal);
    CFStringRef str = NULL;
    UInt32 size = sizeof(str);
    if (AudioObjectGetPropertyData(obj, &a, 0, NULL, &size, &str) != noErr || str == NULL) return nil;
    return (__bridge_transfer NSString *)str;
}

static AudioObjectID DefaultOutputDevice(void) {
    AudioObjectPropertyAddress a = Addr(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    AudioObjectID dev = kAudioObjectUnknown;
    UInt32 size = sizeof(dev);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &dev) != noErr) return kAudioObjectUnknown;
    return dev;
}

static AudioObjectID DefaultInputDevice(void) {
    AudioObjectPropertyAddress a = Addr(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal);
    AudioObjectID dev = kAudioObjectUnknown;
    UInt32 size = sizeof(dev);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &dev) != noErr) return kAudioObjectUnknown;
    return dev;
}

static NSUInteger ChannelCount(AudioObjectID dev, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = Addr(kAudioDevicePropertyStreamConfiguration, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &size) != noErr || size == 0) return 0;
    AudioBufferList *abl = (AudioBufferList *)malloc(size);
    if (!abl) return 0;
    NSUInteger channels = 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, abl) == noErr) {
        for (UInt32 i = 0; i < abl->mNumberBuffers; i++) channels += abl->mBuffers[i].mNumberChannels;
    }
    free(abl);
    return channels;
}

static NSUInteger OutputChannelCount(AudioObjectID dev) {
    return ChannelCount(dev, kAudioObjectPropertyScopeOutput);
}

static NSArray<NSNumber *> *AllDeviceIDs(void) {
    AudioObjectPropertyAddress a = Addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr || size == 0) return @[];
    UInt32 count = size / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *ids = (AudioObjectID *)calloc(count, sizeof(AudioObjectID));
    if (!ids) return @[];
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:count];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids) == noErr) {
        for (UInt32 i = 0; i < count; i++) [out addObject:@(ids[i])];
    }
    free(ids);
    return out;
}

static AudioObjectID DeviceForUID(NSString *uid) {
    for (NSNumber *n in AllDeviceIDs()) {
        AudioObjectID dev = (AudioObjectID)n.unsignedIntValue;
        NSString *u = StringProperty(dev, kAudioDevicePropertyDeviceUID);
        if (u && [u isEqualToString:uid]) return dev;
    }
    return kAudioObjectUnknown;
}

static AudioObjectID OwnProcessObject(void) {
    pid_t pid = getpid();
    AudioObjectPropertyAddress a = Addr(kAudioHardwarePropertyTranslatePIDToProcessObject, kAudioObjectPropertyScopeGlobal);
    AudioObjectID obj = kAudioObjectUnknown;
    UInt32 size = sizeof(obj);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof(pid), &pid, &size, &obj) != noErr) return kAudioObjectUnknown;
    return obj;
}

#pragma mark - TapOutputDevice

@interface TapOutputDevice ()
@property (nonatomic, copy, readwrite) NSString *uid;
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, readwrite) BOOL isDefault;
@property (nonatomic, readwrite) NSUInteger outputChannels;
@end

@implementation TapOutputDevice
@end

#pragma mark - TapCapture

@implementation TapCapture {
    AudioObjectID _tapID;
    AudioObjectID _aggID;
    AudioDeviceIOProcID _procID;
    AudioStreamBasicDescription _fmt;
    float *_scratch;
    UInt32 _scratchFrames;
    TapSamplesHandler _handler;
    AudioObjectID _inputDevID;   // set when capturing a mic directly
    double _inputRate;
}

+ (NSArray<TapOutputDevice *> *)inputDevices {
    AudioObjectID def = DefaultInputDevice();
    NSMutableArray<TapOutputDevice *> *out = [NSMutableArray array];
    for (NSNumber *n in AllDeviceIDs()) {
        AudioObjectID dev = (AudioObjectID)n.unsignedIntValue;
        NSUInteger channels = ChannelCount(dev, kAudioObjectPropertyScopeInput);
        if (channels == 0) continue;
        NSString *uid = StringProperty(dev, kAudioDevicePropertyDeviceUID);
        NSString *name = StringProperty(dev, kAudioObjectPropertyName);
        if (!uid || !name) continue;
        if ([name hasPrefix:@"LiveSubs"]) continue;
        TapOutputDevice *d = [TapOutputDevice new];
        d.uid = uid;
        d.name = name;
        d.isDefault = (dev == def);
        d.outputChannels = channels;
        [out addObject:d];
    }
    return out;
}

- (BOOL)startInputWithDeviceUID:(NSString *)deviceUID handler:(TapSamplesHandler)handler error:(NSError **)error {
    [self stop];
    AudioObjectID dev = kAudioObjectUnknown;
    if (deviceUID.length > 0) dev = DeviceForUID(deviceUID);
    if (dev == kAudioObjectUnknown) dev = DefaultInputDevice();
    if (dev == kAudioObjectUnknown || ChannelCount(dev, kAudioObjectPropertyScopeInput) == 0) {
        if (error) *error = TapError(0, @"No microphone / input device found");
        return NO;
    }
    NSString *devName = StringProperty(dev, kAudioObjectPropertyName);
    _tappedDeviceName = [devName copy] ?: @"Microphone";

    Float64 rate = 0;
    UInt32 rsz = sizeof(rate);
    AudioObjectPropertyAddress ra = Addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    if (AudioObjectGetPropertyData(dev, &ra, 0, NULL, &rsz, &rate) != noErr || rate <= 0) rate = 48000;
    _inputRate = rate;

    _handler = [handler copy];
    AudioDeviceIOProcID procID = NULL;
    OSStatus st = AudioDeviceCreateIOProcIDWithBlock(&procID, dev, NULL,
        ^(const AudioTimeStamp *inNow, const AudioBufferList *inInputData, const AudioTimeStamp *inInputTime,
          AudioBufferList *outOutputData, const AudioTimeStamp *inOutputTime) {
            [self handleDeviceInput:inInputData];
        });
    if (st != noErr || procID == NULL) {
        _handler = nil;
        if (error) *error = TapError(st, @"Couldn't attach to the microphone");
        return NO;
    }
    _inputDevID = dev;
    _procID = procID;
    st = AudioDeviceStart(dev, procID);
    if (st != noErr) {
        [self stop];
        if (error) *error = TapError(st, @"Couldn't start the microphone (check Privacy & Security → Microphone)");
        return NO;
    }
    _sampleRate = rate;
    _tapChannels = ChannelCount(dev, kAudioObjectPropertyScopeInput);
    _running = YES;
    return YES;
}

// HAL IO thread. IOProc buffers are Float32; each buffer is one stream, interleaved.
// Mix only the channels within 20 dB of the loudest one in this block.
- (void)handleDeviceInput:(const AudioBufferList *)abl {
    TapSamplesHandler handler = _handler;
    if (!handler || !abl || abl->mNumberBuffers == 0) return;

    enum { kMaxCh = 64 };
    const float *ptr[kMaxCh];
    UInt32 stride[kMaxCh];
    double energy[kMaxCh];
    UInt32 nch = 0;
    UInt32 frames = UINT32_MAX;

    for (UInt32 b = 0; b < abl->mNumberBuffers && nch < kMaxCh; b++) {
        const AudioBuffer *buf = &abl->mBuffers[b];
        if (!buf->mData || buf->mNumberChannels == 0) continue;
        UInt32 ch = buf->mNumberChannels;
        UInt32 f = buf->mDataByteSize / (ch * (UInt32)sizeof(float));
        if (f == 0) continue;
        if (f < frames) frames = f;
        for (UInt32 c = 0; c < ch && nch < kMaxCh; c++) {
            ptr[nch] = (const float *)buf->mData + c;
            stride[nch] = ch;
            nch++;
        }
    }
    if (nch == 0 || frames == UINT32_MAX || frames == 0) return;

    double loudest = 0;
    for (UInt32 i = 0; i < nch; i++) {
        double e = 0;
        for (UInt32 f = 0; f < frames; f++) { float s = ptr[i][f * stride[i]]; e += (double)s * s; }
        energy[i] = e;
        if (e > loudest) loudest = e;
    }

    [self ensureScratch:frames];
    if (!_scratch) return;
    memset(_scratch, 0, frames * sizeof(float));
    UInt32 used = 0;
    for (UInt32 i = 0; i < nch; i++) {
        if (loudest > 0 && energy[i] < loudest * 0.01) continue;   // > 20 dB below the loudest: skip
        for (UInt32 f = 0; f < frames; f++) _scratch[f] += ptr[i][f * stride[i]];
        used++;
    }
    if (used > 1) {
        float g = 1.0f / (float)used;
        for (UInt32 f = 0; f < frames; f++) _scratch[f] *= g;
    }
    handler(_scratch, frames, _inputRate);
}

+ (NSArray<TapOutputDevice *> *)outputDevices {
    AudioObjectID def = DefaultOutputDevice();
    NSMutableArray<TapOutputDevice *> *out = [NSMutableArray array];
    for (NSNumber *n in AllDeviceIDs()) {
        AudioObjectID dev = (AudioObjectID)n.unsignedIntValue;
        NSUInteger channels = OutputChannelCount(dev);
        if (channels == 0) continue;
        NSString *uid = StringProperty(dev, kAudioDevicePropertyDeviceUID);
        NSString *name = StringProperty(dev, kAudioObjectPropertyName);
        if (!uid || !name) continue;
        if ([name hasPrefix:@"LiveSubs"]) continue;  // our own private aggregate
        TapOutputDevice *d = [TapOutputDevice new];
        d.uid = uid;
        d.name = name;
        d.isDefault = (dev == def);
        d.outputChannels = channels;
        [out addObject:d];
    }
    return out;
}

+ (void)observeDefaultOutputChanges:(dispatch_block_t)handler {
    AudioObjectPropertyAddress a = Addr(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    dispatch_block_t copied = [handler copy];
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(),
                                        ^(UInt32 inNumberAddresses, const AudioObjectPropertyAddress *inAddresses) {
        copied();
    });
}

- (instancetype)init {
    if ((self = [super init])) {
        _tapID = kAudioObjectUnknown;
        _aggID = kAudioObjectUnknown;
        _procID = NULL;
        _scratch = NULL;
        _scratchFrames = 0;
        _inputDevID = kAudioObjectUnknown;
        _inputRate = 0;
        _tappedDeviceName = @"";
    }
    return self;
}

- (void)dealloc {
    [self stop];
    free(_scratch);
}

- (BOOL)startWithDeviceUID:(NSString *)deviceUID handler:(TapSamplesHandler)handler error:(NSError **)error {
    [self stop];

    if (@available(macOS 14.2, *)) {
        AudioObjectID device = kAudioObjectUnknown;
        if (deviceUID.length > 0) device = DeviceForUID(deviceUID);
        BOOL global = (device == kAudioObjectUnknown);
        if (global) device = DefaultOutputDevice();
        if (device == kAudioObjectUnknown) {
            if (error) *error = TapError(0, @"No audio output device found");
            return NO;
        }
        NSString *outUID = StringProperty(device, kAudioDevicePropertyDeviceUID);
        if (!outUID) {
            if (error) *error = TapError(0, @"Couldn't read the output device's ID");
            return NO;
        }
        NSString *devName = StringProperty(device, kAudioObjectPropertyName);
        _tappedDeviceName = [devName copy] ?: @"Output";

        // Leave our own process out of the tap so nothing we play can feed back.
        AudioObjectID own = OwnProcessObject();
        NSArray<NSNumber *> *exclude = (own != kAudioObjectUnknown) ? @[@(own)] : @[];

        CATapDescription *desc = nil;
        if (global) {
            desc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:exclude];
        } else {
            desc = [[CATapDescription alloc] initExcludingProcesses:exclude andDeviceUID:outUID withStream:0];
        }
        desc.name = @"LiveSubs";
        NSString *tapUID = desc.UUID.UUIDString;

        AudioObjectID tapID = kAudioObjectUnknown;
        OSStatus st = AudioHardwareCreateProcessTap(desc, &tapID);
        if (st != noErr || tapID == kAudioObjectUnknown) {
            if (error) *error = TapError(st, @"Couldn't create the system audio tap");
            return NO;
        }
        _tapID = tapID;

        AudioObjectPropertyAddress fa = Addr(kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal);
        UInt32 fsz = sizeof(_fmt);
        memset(&_fmt, 0, sizeof(_fmt));
        st = AudioObjectGetPropertyData(_tapID, &fa, 0, NULL, &fsz, &_fmt);
        if (st != noErr) {
            [self stop];
            if (error) *error = TapError(st, @"Couldn't read the tap's audio format");
            return NO;
        }

        NSDictionary *aggDesc = @{
            @kAudioAggregateDeviceNameKey: @"LiveSubs Tap",
            @kAudioAggregateDeviceUIDKey: [NSUUID UUID].UUIDString,
            @kAudioAggregateDeviceMainSubDeviceKey: outUID,
            @kAudioAggregateDeviceIsPrivateKey: @YES,
            @kAudioAggregateDeviceIsStackedKey: @NO,
            @kAudioAggregateDeviceTapAutoStartKey: @YES,
            @kAudioAggregateDeviceSubDeviceListKey: @[ @{ @kAudioSubDeviceUIDKey: outUID } ],
            @kAudioAggregateDeviceTapListKey: @[ @{ @kAudioSubTapDriftCompensationKey: @YES,
                                                     @kAudioSubTapUIDKey: tapUID } ],
        };
        AudioObjectID aggID = kAudioObjectUnknown;
        st = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)aggDesc, &aggID);
        if (st != noErr || aggID == kAudioObjectUnknown) {
            [self stop];
            if (error) *error = TapError(st, @"Couldn't create the capture device");
            return NO;
        }
        _aggID = aggID;

        _handler = [handler copy];
        AudioDeviceIOProcID procID = NULL;
        st = AudioDeviceCreateIOProcIDWithBlock(&procID, _aggID, NULL,
            ^(const AudioTimeStamp *inNow, const AudioBufferList *inInputData, const AudioTimeStamp *inInputTime,
              AudioBufferList *outOutputData, const AudioTimeStamp *inOutputTime) {
                [self handleInput:inInputData];
            });
        if (st != noErr || procID == NULL) {
            [self stop];
            if (error) *error = TapError(st, @"Couldn't attach to the capture device");
            return NO;
        }
        _procID = procID;

        // First start triggers macOS's "System Audio Recording" permission prompt.
        st = AudioDeviceStart(_aggID, _procID);
        if (st != noErr) {
            [self stop];
            if (error) *error = TapError(st, @"Couldn't start capturing (check Privacy & Security → System Audio Recording)");
            return NO;
        }
        _sampleRate = _fmt.mSampleRate;
        _tapChannels = _fmt.mChannelsPerFrame;
        _running = YES;
        return YES;
    } else {
        if (error) *error = TapError(0, @"System audio capture needs macOS 14.2 or later");
        return NO;
    }
}

- (void)ensureScratch:(UInt32)frames {
    if (frames <= _scratchFrames && _scratch) return;
    free(_scratch);
    _scratch = (float *)calloc(frames, sizeof(float));
    _scratchFrames = _scratch ? frames : 0;
}

// Runs on the HAL IO thread. The tap's channels are the last buffers in the
// aggregate's input list (any inputs of the sub-device, e.g. an interface's
// mic channels, come first), so only those are mixed.
- (void)handleInput:(const AudioBufferList *)abl {
    TapSamplesHandler handler = _handler;
    if (!handler || !abl || abl->mNumberBuffers == 0) return;
    if (!(_fmt.mFormatFlags & kAudioFormatFlagIsFloat) || _fmt.mBitsPerChannel != 32) return;

    UInt32 tapCh = _fmt.mChannelsPerFrame > 0 ? _fmt.mChannelsPerFrame : 2;
    BOOL nonInterleaved = (_fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    UInt32 nb = abl->mNumberBuffers;
    UInt32 frames = 0;

    if (nonInterleaved) {
        UInt32 first = nb > tapCh ? nb - tapCh : 0;
        frames = abl->mBuffers[first].mDataByteSize / (UInt32)sizeof(float);
        if (frames == 0) return;
        [self ensureScratch:frames];
        if (!_scratch) return;
        memset(_scratch, 0, frames * sizeof(float));
        UInt32 used = 0;
        for (UInt32 i = first; i < nb; i++) {
            const AudioBuffer *b = &abl->mBuffers[i];
            if (!b->mData) continue;
            const float *src = (const float *)b->mData;
            UInt32 n = b->mDataByteSize / (UInt32)sizeof(float);
            if (n > frames) n = frames;
            for (UInt32 f = 0; f < n; f++) _scratch[f] += src[f];
            used++;
        }
        if (used > 1) {
            float g = 1.0f / (float)used;
            for (UInt32 f = 0; f < frames; f++) _scratch[f] *= g;
        }
    } else {
        const AudioBuffer *b = &abl->mBuffers[nb - 1];
        UInt32 ch = b->mNumberChannels > 0 ? b->mNumberChannels : tapCh;
        if (!b->mData || ch == 0) return;
        frames = b->mDataByteSize / (ch * (UInt32)sizeof(float));
        if (frames == 0) return;
        [self ensureScratch:frames];
        if (!_scratch) return;
        const float *src = (const float *)b->mData;
        float g = 1.0f / (float)ch;
        for (UInt32 f = 0; f < frames; f++) {
            float acc = 0;
            for (UInt32 c = 0; c < ch; c++) acc += src[f * ch + c];
            _scratch[f] = acc * g;
        }
    }
    handler(_scratch, frames, _fmt.mSampleRate);
}

- (void)stop {
    if (_inputDevID != kAudioObjectUnknown) {
        if (_procID) {
            AudioDeviceStop(_inputDevID, _procID);
            AudioDeviceDestroyIOProcID(_inputDevID, _procID);
            _procID = NULL;
        }
        _inputDevID = kAudioObjectUnknown;
    }
    if (_aggID != kAudioObjectUnknown) {
        if (_procID) {
            AudioDeviceStop(_aggID, _procID);
            AudioDeviceDestroyIOProcID(_aggID, _procID);
            _procID = NULL;
        }
        AudioHardwareDestroyAggregateDevice(_aggID);
        _aggID = kAudioObjectUnknown;
    }
    if (_tapID != kAudioObjectUnknown) {
        if (@available(macOS 14.2, *)) {
            AudioHardwareDestroyProcessTap(_tapID);
        }
        _tapID = kAudioObjectUnknown;
    }
    _handler = nil;
    _running = NO;
}

@end
