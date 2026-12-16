// Plays a check through "DualSense Wireless Controller": a chime on the speaker (channels 1-2), then
// haptic pulses left, right, both (channels 3-4). Needs `dualsense-bt serve` running.
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <math.h>
static _Atomic long t;
static float tone(double s) {                       // 0-2 s: three notes on the speaker
    if (s >= 2) return 0;
    static const double f[] = {523.25, 659.25, 783.99};
    double local = fmod(s, 0.66), env = fmin(1, local / 0.01) * exp(-local * 4);
    return 0.4 * env * sin(2 * M_PI * f[(int)(s / 0.66) % 3] * s);
}
static float pulse(double s) {                      // a 120 ms burst at 160 Hz
    return s >= 0 && s < 0.12 ? 0.9 * sin(2 * M_PI * 160 * s) * sin(M_PI * s / 0.12) : 0;
}
static OSStatus proc(AudioObjectID d, const AudioTimeStamp *n, const AudioBufferList *in, const AudioTimeStamp *it,
                     AudioBufferList *out, const AudioTimeStamp *ot, void *x) {
    int ch = out->mBuffers[0].mNumberChannels, frames = out->mBuffers[0].mDataByteSize / 4 / ch;
    float *o = out->mBuffers[0].mData;
    for (int i = 0; i < frames; i++, t++) {
        double s = t / 48000.0;
        float l = 0, r = 0;
        for (int k = 0; k < 3; k++) l += pulse(s - 2.5 - 0.3 * k);   // left x3
        for (int k = 0; k < 3; k++) r += pulse(s - 3.8 - 0.3 * k);   // right x3
        for (int k = 0; k < 3; k++) { float b = pulse(s - 5.1 - 0.3 * k); l += b; r += b; } // both x3
        float m = tone(s);
        o[i * ch] = m; o[i * ch + 1] = m;
        if (ch >= 4) { o[i * ch + 2] = l; o[i * ch + 3] = r; }
    }
    return 0;
}
int main(void) {
    CFStringRef u = CFSTR("DualSenseOut_UID"); AudioObjectID d = 0; UInt32 n = sizeof d;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &n, &d);
    if (!d) { fprintf(stderr, "DualSense audio device not installed.\n"); return 1; }
    AudioDeviceIOProcID id;
    AudioDeviceCreateIOProcID(d, proc, NULL, &id);
    AudioDeviceStart(d, id);
    printf("0 s chime on the speaker; 2.5 s left x3; 3.8 s right x3; 5.1 s both x3\n");
    sleep(7);
    AudioDeviceStop(d, id);
    return 0;
}
