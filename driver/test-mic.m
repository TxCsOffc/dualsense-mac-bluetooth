// Records 8 s from a device as an app would (default: "DualSense Wireless Controller"), prints the level each
// half second and saves a wav: test-mic [device-UID] [file.wav]. The DualSense one needs `dualsense-bt serve`.
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <math.h>
static float pcm[48000 * 9];
static _Atomic int n;
static OSStatus proc(AudioObjectID d, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it,
                     AudioBufferList *out, const AudioTimeStamp *ot, void *x) {
    int ch = in->mBuffers[0].mNumberChannels, frames = in->mBuffers[0].mDataByteSize / 4 / ch;
    const float *s = in->mBuffers[0].mData;
    for (int i = 0; i < frames && n < 48000 * 9; i++) pcm[n++] = s[i * ch];
    return 0;
}
int main(int argc, char **argv) {
    CFStringRef u = (__bridge CFStringRef)@(argc > 1 ? argv[1] : "DualSenseMic_UID"); AudioObjectID d = 0; UInt32 sz = sizeof d;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &sz, &d);
    if (!d) { fprintf(stderr, "DualSense audio device not installed.\n"); return 1; }
    AudioDeviceIOProcID id;
    AudioDeviceCreateIOProcID(d, proc, NULL, &id);
    AudioDeviceStart(d, id);
    sleep(8);
    AudioDeviceStop(d, id);
    for (int s = 0; s < 16; s++) {
        double peak = 0;
        for (int i = s * 24000; i < (s + 1) * 24000 && i < n; i++) peak = fmax(peak, fabs(pcm[i]));
        printf("%4.1f s: peak %.3f %s\n", s / 2.0, peak, [@"" stringByPaddingToLength:(int)(fmin(60, peak * 200)) withString:@"#" startingAtIndex:0].UTF8String);
    }
    FILE *f = fopen(argc > 2 ? argv[2] : "build/mic-test.wav", "wb");
    uint32_t bytes = n * 2, h[11] = {0x46464952, 36 + bytes, 0x45564157, 0x20746d66, 16, 0x00010001, 48000, 96000, 0x00100002, 0x61746164, bytes};
    fwrite(h, 4, 11, f);
    for (int i = 0; i < n; i++) { int16_t v = fmax(-32768, fmin(32767, pcm[i] * 32767)); fwrite(&v, 2, 1, f); }
    fclose(f);
    return 0;
}
