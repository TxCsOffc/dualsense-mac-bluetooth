// Prints every CoreAudio property a program sees on the DualSense USB devices.
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
static NSString *str(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope sc) {
    AudioObjectPropertyAddress a = {s, sc, 0}; CFStringRef v = NULL; UInt32 n = sizeof v;
    if (AudioObjectGetPropertyData(o, &a, 0, NULL, &n, &v) || !v) return @"-"; return (__bridge_transfer NSString *)v;
}
static UInt32 u32(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope sc) {
    AudioObjectPropertyAddress a = {s, sc, 0}; UInt32 v = 0, n = 4; AudioObjectGetPropertyData(o, &a, 0, NULL, &n, &v); return v;
}
static void scope(AudioObjectID d, AudioObjectPropertyScope sc, const char *name) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyStreamConfiguration, sc, 0}; UInt32 n = 0;
    if (AudioObjectGetPropertyDataSize(d, &a, 0, NULL, &n) || !n) return;
    AudioBufferList *b = malloc(n); AudioObjectGetPropertyData(d, &a, 0, NULL, &n, b);
    int ch = 0; for (UInt32 i = 0; i < b->mNumberBuffers; i++) ch += b->mBuffers[i].mNumberChannels; free(b);
    if (!ch) return;
    printf("  %s: %d channels, latency %u, safety %u\n", name, ch, u32(d, kAudioDevicePropertyLatency, sc), u32(d, kAudioDevicePropertySafetyOffset, sc));
    for (int c = 1; c <= ch; c++) {
        AudioObjectPropertyAddress e = {kAudioObjectPropertyElementName, sc, c}; CFStringRef v = NULL; UInt32 m = sizeof v;
        AudioObjectGetPropertyData(d, &e, 0, NULL, &m, &v);
        printf("    ch%d name=%s\n", c, v ? [(__bridge_transfer NSString *)v UTF8String] : "-");
    }
    a.mSelector = kAudioDevicePropertyPreferredChannelLayout; n = 0;
    if (!AudioObjectGetPropertyDataSize(d, &a, 0, NULL, &n) && n) {
        AudioChannelLayout *l = malloc(n); AudioObjectGetPropertyData(d, &a, 0, NULL, &n, l);
        printf("    layout tag 0x%x, %u descriptions:", l->mChannelLayoutTag, l->mNumberChannelDescriptions);
        for (UInt32 i = 0; i < l->mNumberChannelDescriptions; i++) printf(" %u", l->mChannelDescriptions[i].mChannelLabel);
        printf("\n"); free(l);
    }
    a.mSelector = kAudioDevicePropertyStreams; n = 0; AudioObjectGetPropertyDataSize(d, &a, 0, NULL, &n);
    AudioStreamID *s = malloc(n); AudioObjectGetPropertyData(d, &a, 0, NULL, &n, s);
    for (UInt32 i = 0; i < n / 4; i++) {
        AudioObjectPropertyAddress f = {kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal, 0}; UInt32 m = 0;
        AudioObjectGetPropertyDataSize(s[i], &f, 0, NULL, &m);
        AudioStreamRangedDescription *r = malloc(m); AudioObjectGetPropertyData(s[i], &f, 0, NULL, &m, r);
        printf("    stream %u terminal 0x%x formats:", i, u32(s[i], kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal));
        for (UInt32 k = 0; k < m / sizeof *r; k++)
            printf(" [%.0f Hz %u ch %u bit flags 0x%x]", r[k].mFormat.mSampleRate, r[k].mFormat.mChannelsPerFrame, r[k].mFormat.mBitsPerChannel, r[k].mFormat.mFormatFlags);
        printf("\n"); free(r);
    }
    free(s);
}
int main(void) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0}; UInt32 n = 0;
    AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &n);
    AudioObjectID *d = malloc(n); AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, d);
    for (UInt32 i = 0; i < n / 4; i++) {
        NSString *name = str(d[i], kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal);
        if (![name containsString:@"DualSense"] && ![name containsString:@"Wireless Controller"]) continue;
        printf("%s\n  manufacturer=%s\n  model UID=%s\n  transport=0x%x clock domain=%u\n  rate=%.0f\n", name.UTF8String,
               str(d[i], kAudioObjectPropertyManufacturer, kAudioObjectPropertyScopeGlobal).UTF8String,
               str(d[i], kAudioDevicePropertyModelUID, kAudioObjectPropertyScopeGlobal).UTF8String,
               u32(d[i], kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal),
               u32(d[i], kAudioDevicePropertyClockDomain, kAudioObjectPropertyScopeGlobal), 48000.0);
        printf("  UID=<removed: holds the USB location>\n");
        scope(d[i], kAudioObjectPropertyScopeOutput, "output");
        scope(d[i], kAudioObjectPropertyScopeInput, "input");
    }
}
