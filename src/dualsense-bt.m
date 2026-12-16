// dualsense-bt: play Mac audio on a DualSense's speaker over Bluetooth, and record its microphone.
// Report layout learned from awalol/DS5Dongle (MIT). See docs/how-it-works.md.
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/hid/IOHIDLib.h>
#include <math.h>
#include <opus.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static volatile sig_atomic_t stopping;
static void on_signal(int s) { stopping = 1; }

// ---------------------------------------------------------------- the pad

enum { SONY = 0x054c, DUALSENSE = 0x0ce6, AUDIO_REPORT = 547, OPUS_BYTES = 200, MIC_BYTES = 71 };

static IOHIDDeviceRef pad;
static uint8_t sequence, counter;

static uint32_t crc32_report(const uint8_t *data, size_t n) {
    // Sony's Bluetooth checksum: CRC-32 over 0xA2 (HID output header) and the report.
    uint32_t c = ~0u;
    for (size_t i = 0; i <= n; i++) {
        c ^= i ? data[i - 1] : 0xA2;
        for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & -(c & 1));
    }
    return ~c;
}

static void seal(uint8_t *report, size_t n) {
    uint32_t c = crc32_report(report, n - 4);
    memcpy(report + n - 4, &c, 4);
}

static bool pad_send(uint8_t *report, size_t n) {
    seal(report, n);
    return IOHIDDeviceSetReport(pad, kIOHIDReportTypeOutput, report[0], report, n) == kIOReturnSuccess;
}

// Routes sound to the built-in speaker and switches the microphone path.
static void pad_route(bool speaker, bool mic) {
    uint8_t r[78] = {0x31, (uint8_t)(sequence++ << 4), 0x10};
    uint8_t *c = r + 3;
    c[0] = 0x80 | 0x40 | 0x20;                          // audio control, mic volume, speaker volume are valid
    c[1] = 0x80 | 0x02;                                 // speaker preamp, power save are valid
    c[5] = speaker ? 0x64 : 0;                          // speaker volume
    c[6] = mic ? 0x10 : 0;                              // mic gain; 0x40 overloads
    c[7] = (speaker ? 0x30 : 0) | (mic ? 0x01 : 0);     // output path, built-in mic
    c[37] = 0x02;                                       // speaker preamp gain
    pad_send(r, sizeof r);
}

static void pad_mic_stream(bool on) {
    uint8_t r[142] = {0x32, (uint8_t)(sequence++ << 4), 0x91, 1, on ? 3 : 2};
    pad_send(r, sizeof r);
}

static int hid_number(IOHIDDeviceRef d, CFStringRef key) {
    int v = 0;
    CFNumberRef n = IOHIDDeviceGetProperty(d, key);
    if (n) CFNumberGetValue(n, kCFNumberIntType, &v);
    return v;
}

static bool pad_open(double wait) {
    IOHIDManagerRef m = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(m, (__bridge CFDictionaryRef)
        @{@kIOHIDVendorIDKey: @(SONY), @kIOHIDProductIDKey: @(DUALSENSE), @kIOHIDTransportKey: @"Bluetooth"});
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    for (double t = now(); !pad && !stopping && now() - t < wait;) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
        NSSet *found = CFBridgingRelease(IOHIDManagerCopyDevices(m));
        for (id d in found) {
            // macOS lists the pad twice; take an entry that accepts the long report.
            IOHIDDeviceRef dev = (__bridge IOHIDDeviceRef)d;
            if (hid_number(dev, CFSTR(kIOHIDMaxOutputReportSizeKey)) >= AUDIO_REPORT) { pad = (IOHIDDeviceRef)CFRetain(dev); break; }
        }
    }
    if (!pad) { fprintf(stderr, "No DualSense on Bluetooth. Press PS and try again.\n"); return false; }
    IOReturn e = IOHIDDeviceOpen(pad, kIOHIDOptionsTypeNone);
    if (e) { fprintf(stderr, "Could not open the DualSense (0x%x).\n", e); return false; }
    // Reading the calibration report switches the pad to its full Bluetooth reports.
    uint8_t f[64] = {5};
    CFIndex n = sizeof f;
    IOHIDDeviceGetReport(pad, kIOHIDReportTypeFeature, 5, f, &n);
    return true;
}

// Report 0x39: 64 stereo haptic samples (silent here) and two 10 ms Opus frames.
static void build_audio_report(uint8_t r[AUDIO_REPORT], OpusEncoder *enc, const float mono[960]) {
    memset(r, 0, AUDIO_REPORT);
    const uint8_t head[] = {0x39, (uint8_t)(sequence++ << 4), 0x91, 6, 0x7e, 48, 48, 48, 48, counter, 0xd2, 64};
    memcpy(r, head, sizeof head);
    counter += 2;
    r[140] = 0xd3;
    r[141] = OPUS_BYTES;
    for (int f = 0; f < 2; f++) {
        float lr[960];
        for (int i = 0; i < 480; i++) lr[2 * i] = lr[2 * i + 1] = mono[480 * f + i];
        if (opus_encode_float(enc, lr, 480, r + 142 + OPUS_BYTES * f, OPUS_BYTES) != OPUS_BYTES)
            memset(r + 142 + OPUS_BYTES * f, 0, OPUS_BYTES);
    }
    seal(r, AUDIO_REPORT);
}

static OpusEncoder *encoder(void) {
    int e;
    OpusEncoder *o = opus_encoder_create(48000, 2, OPUS_APPLICATION_RESTRICTED_LOWDELAY, &e);
    if (!o) return NULL;
    opus_encoder_ctl(o, OPUS_SET_EXPERT_FRAME_DURATION(OPUS_FRAMESIZE_10_MS));
    opus_encoder_ctl(o, OPUS_SET_BITRATE(OPUS_BYTES * 8 * 100));
    opus_encoder_ctl(o, OPUS_SET_VBR(0));
    opus_encoder_ctl(o, OPUS_SET_FORCE_CHANNELS(2));
    opus_encoder_ctl(o, OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_FULLBAND));
    return o;
}

// ---------------------------------------------------------------- resampling 48 -> 45 kHz

// The pad plays 960 samples per 64/3000 s, i.e. 45 kHz, whatever the Opus header says.
enum { TAPS = 64, PHASES = 512, RING = 1 << 16 };
static float sinc[PHASES + 1][TAPS], ring[RING];
static _Atomic uint64_t written;

static double bessel(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 40; k++) { term *= (x / 2 / k) * (x / 2 / k); sum += term; }
    return sum;
}

static void make_sinc(void) {
    const double cut = 0.452; // just under the 22.5 kHz the output can hold
    for (int p = 0; p <= PHASES; p++) {
        double sum = 0, h[TAPS];
        for (int t = 0; t < TAPS; t++) {
            double x = t - (TAPS / 2 - 1) - (double)p / PHASES, w = x / (TAPS / 2.0);
            double window = fabs(w) >= 1 ? 0 : bessel(9 * sqrt(1 - w * w)) / bessel(9);
            h[t] = window * (x == 0 ? 2 * cut : sin(2 * M_PI * cut * x) / (M_PI * x));
            sum += h[t];
        }
        for (int t = 0; t < TAPS; t++) sinc[p][t] = h[t] / sum;
    }
}

static float interpolate(uint64_t at, double frac) {
    double ph = frac * PHASES;
    int q = (int)ph;
    float u = ph - q, y = 0;
    for (int t = 0; t < TAPS; t++)
        y += (sinc[q][t] + u * (sinc[q + 1][t] - sinc[q][t])) * ring[(at + RING - TAPS / 2 + 1 + t) % RING];
    return y;
}

// Loud surround mixes can pass full scale: straight up to 0.8, bends gently above.
static float soft_limit(float x) {
    float a = fabsf(x);
    return a <= 0.8f ? x : copysignf(0.8f + 0.2f * tanhf((a - 0.8f) / 0.2f), x);
}

// ---------------------------------------------------------------- Mac audio

static AudioObjectID default_output(void) {
    AudioObjectID d = 0;
    UInt32 n = sizeof d;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, &d);
    return d;
}

static bool set_default_output(AudioObjectID d) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};
    return !AudioObjectSetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, sizeof d, &d);
}

static NSString *device_uid(AudioObjectID d) {
    CFStringRef s = NULL;
    UInt32 n = sizeof s;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectGetPropertyData(d, &a, 0, NULL, &n, &s);
    return CFBridgingRelease(s);
}

static AudioObjectID device_with_uid(NSString *uid) {
    AudioObjectID ids[128];
    UInt32 n = sizeof ids;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0};
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, ids)) return 0;
    for (UInt32 i = 0; i < n / sizeof *ids; i++)
        if ([device_uid(ids[i]) isEqual:uid]) return ids[i];
    return 0;
}

@interface Capture : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate>
@property AVCaptureSession *session;
@end
@implementation Capture
- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c {
    const AudioStreamBasicDescription *d = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sb));
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sb);
    if (!d || !block) return;
    NSMutableData *data = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(block)];
    CMBlockBufferCopyDataBytes(block, 0, data.length, data.mutableBytes);
    int channels = d->mChannelsPerFrame, frames = (int)(data.length / 4 / channels);
    const float *x = data.bytes;
    static const float gain[8] = {0.5f, 0.5f, 0.71f, 0, 0.35f, 0.35f, 0.35f, 0.35f}; // L R C LFE and surrounds
    uint64_t w = written;
    for (int i = 0; i < frames; i++) {
        float m = channels == 1 ? x[i] : 0;
        if (channels > 1) for (int k = 0; k < channels && k < 8; k++) m += gain[k] * x[i * channels + k];
        ring[(w + i) % RING] = m;
    }
    written = w + frames;
}
@end

static Capture *start_capture(AVCaptureDevice *device) {
    dispatch_semaphore_t asked = dispatch_semaphore_create(0);
    __block BOOL allowed = NO;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) { allowed = ok; dispatch_semaphore_signal(asked); }];
    dispatch_semaphore_wait(asked, DISPATCH_TIME_FOREVER);
    if (!allowed) { fprintf(stderr, "Allow your terminal app under System Settings > Privacy & Security > Microphone.\n"); return nil; }
    NSError *e = nil;
    AVCaptureDeviceInput *in = [AVCaptureDeviceInput deviceInputWithDevice:device error:&e];
    if (!in) { fprintf(stderr, "Could not listen to BlackHole: %s\n", e.localizedDescription.UTF8String); return nil; }
    Capture *c = [Capture new];
    c.session = [AVCaptureSession new];
    AVCaptureAudioDataOutput *out = [AVCaptureAudioDataOutput new];
    out.audioSettings = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @48000, AVLinearPCMIsFloatKey: @YES,
                          AVLinearPCMBitDepthKey: @32, AVLinearPCMIsNonInterleaved: @NO, AVLinearPCMIsBigEndianKey: @NO};
    [out setSampleBufferDelegate:c queue:dispatch_queue_create("capture",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0))];
    [c.session addInput:in];
    [c.session addOutput:out];
    [c.session startRunning];
    return c.session.running ? c : nil;
}

// ---------------------------------------------------------------- commands

static int play(double wait) {
    AVCaptureDevice *hole = nil;
    for (AVCaptureDevice *d in [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeMicrophone]
             mediaType:AVMediaTypeAudio position:AVCaptureDevicePositionUnspecified].devices)
        if ([d.localizedName hasPrefix:@"BlackHole"]) hole = d;
    if (!hole) { fprintf(stderr, "BlackHole is not installed: brew install blackhole-16ch, then restart the Mac.\n"); return 1; }
    if (!pad_open(wait)) return 1;
    OpusEncoder *enc = encoder();
    make_sinc();
    Capture *capture = start_capture(hole);
    if (!enc || !capture) return 1;

    AudioObjectID before = default_output(), hole_id = device_with_uid(hole.uniqueID);
    if (!set_default_output(hole_id)) fprintf(stderr, "Select %s as the Mac's output yourself.\n", hole.localizedName.UTF8String);
    pad_route(true, false);
    printf("Mac audio now plays on the DualSense. Ctrl-C stops.\n");

    const double period = 64 / 3000.0, target = 48000 * 0.06;
    uint64_t at = written;
    double frac = 0, smooth = 0, next = now(), started = now(), checked = started;
    long sent = 0, sent_before = 0, failed_in_row = 0;
    bool primed = false, warned = false;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    while (!stopping && failed_in_row < 40) {
        next += period;
        double left = next - now();
        if (left > 0) usleep(left * 1e6); else if (left < -0.1) next = now();

        // Keep about 60 ms buffered; a tiny speed change absorbs the clocks' drift.
        double fill = (double)(written - at) - frac;
        if (fill > target + 48000 * 0.15) { at = written - (uint64_t)target; frac = 0; fill = target; }
        smooth = primed && smooth ? smooth + (fill - smooth) * 0.004 : target;
        double step = 48000 * period / 960 * (1 + fmax(-0.002, fmin(0.002, (smooth - target) / target * 0.004)));
        if (!primed && fill >= target + 1024) primed = true;
        if (primed && fill < 960 * step + TAPS) primed = false;
        float out[960] = {0};
        if (primed) for (int i = 0; i < 960; i++) {
            out[i] = soft_limit(interpolate(at, frac));
            for (frac += step; frac >= 1; frac -= 1) at++;
        }
        uint8_t report[AUDIO_REPORT];
        build_audio_report(report, enc, out);
        bool ok = pad_send(report, sizeof report);
        failed_in_row = ok ? 0 : failed_in_row + 1;
        sent += ok;
        if (now() - checked > 4) {
            double rate = (sent - sent_before) / (now() - checked);
            if (rate < 42 && !warned) {
                warned = true;
                printf("Only %.0f of 47 packets a second get through: macOS is putting the link to sleep.\n"
                       "Fix: sudo ./link.sh on\n", rate);
            }
            checked = now();
            sent_before = sent;
        }
    }
    if (failed_in_row) printf("The DualSense is gone.\n"); else pad_route(false, false);
    [capture.session stopRunning];
    if (default_output() == hole_id && before != hole_id) set_default_output(before);
    printf("Stopped. Mac audio is back on its previous output.\n");
    return failed_in_row != 0;
}

static struct { int16_t *pcm; _Atomic int n; int max; _Atomic int frames, bad; _Atomic bool on; OpusDecoder *dec; } mic;

static void on_input(void *x, IOReturn e, void *s, IOHIDReportType t, uint32_t id, uint8_t *p, CFIndex n) {
    if (id != 0x31 || n < 3 + MIC_BYTES || !(p[1] & 2)) return; // bit 1: this report carries sound, not buttons
    int16_t pcm[960];
    int got = opus_decode(mic.dec, p + 3, MIC_BYTES, pcm, 960, 0);
    mic.frames++;
    if (!mic.on) return;
    if (got <= 0) { mic.bad++; return; }
    if (mic.n + got <= mic.max) { memcpy(mic.pcm + mic.n, pcm, got * 2); mic.n += got; }
}

static void run_for(double s) { for (double t = now(); !stopping && now() - t < s;) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false); }

static int record(const char *path, double seconds, double wait) {
    static uint8_t buffer[1024];
    int e;
    if (!pad_open(wait)) return 1;
    mic.dec = opus_decoder_create(48000, 1, &e);
    mic.max = 48000 * (seconds + 1);
    mic.pcm = calloc(mic.max, 2);
    IOHIDDeviceRegisterInputReportCallback(pad, buffer, sizeof buffer, on_input, NULL);
    IOHIDDeviceScheduleWithRunLoop(pad, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    run_for(0.5);
    pad_route(false, true);
    pad_mic_stream(true);
    for (double t = now(); mic.frames < 20 && !stopping && now() - t < 4;) run_for(0.05);
    if (mic.frames < 20) fprintf(stderr, "The microphone sends nothing.\n");
    else {
        printf("Recording %.0f s...\n", seconds);
        fflush(stdout);
        mic.on = true;
        run_for(seconds);
        mic.on = false;
    }
    pad_mic_stream(false);
    pad_route(false, false);
    if (!mic.n) return 1;
    uint32_t bytes = mic.n * 2, h[11] = {0x46464952, 36 + bytes, 0x45564157, 0x20746d66, 16, 0x00010001, 48000, 96000, 0x00100002, 0x61746164, bytes};
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return 1; }
    fwrite(h, 4, 11, f);
    fwrite(mic.pcm, 2, mic.n, f);
    fclose(f);
    printf("Saved %.1f s to %s (%d damaged frames).\n", mic.n / 48000.0, path, mic.bad);
    return 0;
}

// Checks everything that needs no pad: layout, checksum, resampler and codec.
static int selftest(void) {
    make_sinc();
    OpusEncoder *enc = encoder();
    int e, bad = 0;
    OpusDecoder *dec = opus_decoder_create(48000, 2, &e);
    for (int i = 0; i < RING; i++) ring[i] = 0.5f * sin(2 * M_PI * 12000 * i / 48000.0);
    uint64_t at = 1024;
    double frac = 0, step = 16 / 15.0, a = 0, b = 0, sum = 0;
    static float all[960 * 40];
    for (int k = 0; k < 40; k++) {
        float *out = all + 960 * k;
        for (int i = 0; i < 960; i++) { out[i] = interpolate(at, frac); for (frac += step; frac >= 1; frac -= 1) at++; }
        uint8_t r[AUDIO_REPORT];
        float back[960];
        build_audio_report(r, enc, out);
        uint32_t c;
        memcpy(&c, r + 543, 4);
        bad += r[0] != 0x39 || r[10] != 0xd2 || r[140] != 0xd3 || r[141] != 200 || c != crc32_report(r, 543);
        for (int f = 0; f < 2; f++) bad += opus_decode_float(dec, r + 142 + 200 * f, 200, back, 480, 0) != 480;
    }
    int n = 960 * 40;
    for (int i = 0; i < n; i++) { double t = 2 * M_PI * 12000 * i / 45000.0; a += all[i] * sin(t); b += all[i] * cos(t); }
    a *= 2.0 / n; b *= 2.0 / n;
    for (int i = 0; i < n; i++) { double t = 2 * M_PI * 12000 * i / 45000.0; sum += pow(all[i] - a * sin(t) - b * cos(t), 2); }
    double noise = 10 * log10(2 * sum / n / (a * a + b * b));
    printf("reports: %s, 12 kHz tone: level %.3f (want 0.500), noise %.0f dB\n", bad ? "BAD" : "ok", hypot(a, b), noise);
    return bad || fabs(hypot(a, b) - 0.5) > 0.005 || noise > -70;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGINT, on_signal);
        signal(SIGTERM, on_signal);
        const char *cmd = argc > 1 ? argv[1] : "";
        if (!strcmp(cmd, "play")) return play(30);
        if (!strcmp(cmd, "record")) {
            double s = argc > 3 ? atof(argv[3]) : 10;
            if (s < 1 || s > 3600) { fprintf(stderr, "Seconds: 1 to 3600.\n"); return 2; }
            return record(argc > 2 ? argv[2] : "dualsense-mic.wav", s, 30);
        }
        if (!strcmp(cmd, "selftest")) return selftest();
        fprintf(stderr, "dualsense-bt play                     Mac audio on the DualSense speaker\n"
                        "dualsense-bt record [file.wav] [sec]  record the DualSense microphone\n"
                        "dualsense-bt selftest                 check without a pad\n");
        return 2;
    }
}
