// dsprobe: what a Windows program in Wine sees of a DualSense, and whether each feature reaches the pad.
// Writes to the console and to C:\dsprobe.txt. Build: wine/build.sh
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <initguid.h>
#include <setupapi.h>
#include <hidsdi.h>
#include <hidpi.h>
#include <devpkey.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <functiondiscoverykeys_devpkey.h>
#include <xinput.h>
#include <stdio.h>
#include <stdint.h>
#include <math.h>

static FILE *log_file;
static void out(const char *fmt, ...) {
    va_list a;
    va_start(a, fmt); vprintf(fmt, a); va_end(a);
    va_start(a, fmt); if (log_file) { vfprintf(log_file, fmt, a); fflush(log_file); } va_end(a);
}

static void guid_str(const GUID *g, char *s) {
    sprintf(s, "{%08lX-%04X-%04X-%02X%02X-%02X%02X%02X%02X%02X%02X}", g->Data1, g->Data2, g->Data3, g->Data4[0],
            g->Data4[1], g->Data4[2], g->Data4[3], g->Data4[4], g->Data4[5], g->Data4[6], g->Data4[7]);
}

// ---------------------------------------------------------------- HID

static uint32_t crc32_bt(const uint8_t *d, size_t n) {          // Sony's Bluetooth checksum, 0xA2 first
    uint32_t c = ~0u;
    for (size_t i = 0; i <= n; i++) {
        c ^= i ? d[i - 1] : 0xA2;
        for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & -(c & 1));
    }
    return ~c;
}

typedef struct { HANDLE h; int bt, out_len, in_len, feat_len; GUID container; int has_container; char instance[256]; } Pad;
static uint8_t seq;

static BOOL pad_write(Pad *p, uint8_t *c /* 47-byte common block */) {
    uint8_t r[600] = {0};
    int n;
    if (p->bt) {
        n = 78;
        r[0] = 0x31; r[1] = (uint8_t)(seq++ << 4); r[2] = 0x10;
        memcpy(r + 3, c, 47);
        uint32_t crc = crc32_bt(r, n - 4);
        memcpy(r + n - 4, &crc, 4);
    } else {
        n = p->out_len > 48 ? p->out_len : 48;
        r[0] = 0x02;
        memcpy(r + 1, c, 47);
    }
    OVERLAPPED ov = {0};
    ov.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    DWORD put = 0;
    BOOL ok = WriteFile(p->h, r, n, NULL, &ov) || GetLastError() == ERROR_IO_PENDING;
    ok = ok && WaitForSingleObject(ov.hEvent, 1000) == WAIT_OBJECT_0 && GetOverlappedResult(p->h, &ov, &put, FALSE);
    CloseHandle(ov.hEvent);
    return ok;
}

static int find_pad(Pad *p, int quiet) {
    GUID hid;
    HidD_GetHidGuid(&hid);
    HDEVINFO set = SetupDiGetClassDevsW(&hid, NULL, NULL, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    SP_DEVICE_INTERFACE_DATA ifd = {sizeof ifd};
    int found = 0;
    for (DWORD i = 0; SetupDiEnumDeviceInterfaces(set, NULL, &hid, i, &ifd); i++) {
        DWORD need = 0;
        SetupDiGetDeviceInterfaceDetailW(set, &ifd, NULL, 0, &need, NULL);
        SP_DEVICE_INTERFACE_DETAIL_DATA_W *det = calloc(1, need);
        det->cbSize = sizeof *det;
        SP_DEVINFO_DATA dev = {sizeof dev};
        SetupDiGetDeviceInterfaceDetailW(set, &ifd, det, need, NULL, &dev);
        HANDLE h = CreateFileW(det->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                               OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL);
        HIDD_ATTRIBUTES at = {sizeof at};
        if (h != INVALID_HANDLE_VALUE && HidD_GetAttributes(h, &at) && at.VendorID == 0x054C &&
            (at.ProductID == 0x0CE6 || at.ProductID == 0x0DF2)) {
            PHIDP_PREPARSED_DATA pp;
            HIDP_CAPS caps = {0};
            if (HidD_GetPreparsedData(h, &pp)) { HidP_GetCaps(pp, &caps); HidD_FreePreparsedData(pp); }
            WCHAR prod[128] = L"?";
            HidD_GetProductString(h, prod, sizeof prod);
            char inst[256] = "?";
            SetupDiGetDeviceInstanceIdA(set, &dev, inst, sizeof inst, NULL);
            DEVPROPTYPE type;
            GUID cont;
            int has = SetupDiGetDevicePropertyW(set, &dev, &DEVPKEY_Device_ContainerId, &type, (BYTE *)&cont, sizeof cont, NULL, 0);
            char cs[64] = "none";
            if (has) guid_str(&cont, cs);
            if (!quiet)
                out("HID  %04X:%04X \"%ls\"%s\n     instance %s\n     report lengths: input %d, output %d, feature %d\n     container %s\n",
                    at.VendorID, at.ProductID, prod, caps.OutputReportByteLength ? "" : "  (Wine's gamepad copy: buttons only)",
                    inst, caps.InputReportByteLength, caps.OutputReportByteLength, caps.FeatureReportByteLength, cs);
            if (!found && caps.OutputReportByteLength > 0) {
                found = 1;
                p->h = h; p->out_len = caps.OutputReportByteLength; p->in_len = caps.InputReportByteLength;
                p->feat_len = caps.FeatureReportByteLength; p->has_container = has; p->container = cont;
                strcpy(p->instance, inst);
                h = INVALID_HANDLE_VALUE;
            }
        }
        if (h != INVALID_HANDLE_VALUE) CloseHandle(h);
        free(det);
    }
    SetupDiDestroyDeviceInfoList(set);
    return found;
}

static void probe_input(Pad *p) {
    // The calibration feature report also switches a Bluetooth pad to its full reports.
    uint8_t f[600] = {0x05};
    BOOL calib = HidD_GetFeature(p->h, f, p->feat_len > 41 ? p->feat_len : 41);
    out("     calibration report 0x05: %s\n", calib ? "read" : "FAILED");
    uint8_t fw[600] = {0x20};
    if (HidD_GetFeature(p->h, fw, p->feat_len > 64 ? p->feat_len : 64))
        out("     firmware report 0x20: build %.11s %.8s\n", fw + 1, fw + 12);
    uint8_t r[600];
    DWORD got;
    int reports = 0, id = -1, buttons_seen = 0;
    double gyro_max = 0;
    int bat = -1;
    DWORD start = GetTickCount();
    OVERLAPPED ov = {0};
    ov.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    while (GetTickCount() - start < 2000) {
        ResetEvent(ov.hEvent);
        if (!ReadFile(p->h, r, p->in_len, NULL, &ov) && GetLastError() != ERROR_IO_PENDING) break;
        if (WaitForSingleObject(ov.hEvent, 500) != WAIT_OBJECT_0) { CancelIo(p->h); break; }
        if (!GetOverlappedResult(p->h, &ov, &got, FALSE) || !got) break;
        reports++;
        id = r[0];
        const uint8_t *s = r[0] == 0x31 ? r + 2 : r + 1;     // the shared input layout
        if (r[0] == 0x31 || r[0] == 0x01) {
            if (s[7] & 0xF0 || s[8] || (s[7] & 0x0F) != 8) buttons_seen = 1;
            int16_t gx = s[15] | s[16] << 8;
            if (fabs(gx) > gyro_max) gyro_max = fabs(gx);
            if (got > 54) bat = s[52] & 0x0F;
        }
    }
    p->bt = id == 0x31;
    out("     input: %d reports in 2 s, id 0x%02X (%s), sticks %d/%d %d/%d, buttons %s, gyro %s, battery %s\n",
        reports, id, id == 0x31 ? "Bluetooth, full" : id == 0x01 ? (got > 20 ? "USB" : "Bluetooth, simple") : "?",
        r[1], r[2], r[3], r[4], buttons_seen ? "pressed" : "idle", gyro_max > 0 ? "moving" : "still",
        bat >= 0 ? (bat >= 10 ? "full" : (char[]){'0' + bat, '0', '%', 0}) : "?");
}

static void probe_output(Pad *p) {
    uint8_t c[47];
    out("OUT  light bar red, player LED, rumble, R2 stiff (2 s) ... ");
    memset(c, 0, sizeof c);
    c[0] = 0x01 | 0x02 | 0x04;                  // rumble, haptics select, right trigger
    c[1] = 0x04 | 0x10;                         // light bar, player LEDs
    c[2] = 160; c[3] = 160;                     // motors
    uint8_t stiff[11] = {0x21, 0xFF, 0x03, 0xFF, 0xFF, 0xFF, 0x3F};
    memcpy(c + 10, stiff, 11);
    c[43] = 0x04;                               // middle player LED
    c[44] = 255; c[45] = 0; c[46] = 0;
    BOOL ok = pad_write(p, c);
    Sleep(400);
    c[2] = c[3] = 0;
    ok &= pad_write(p, c);
    Sleep(1600);
    memset(c, 0, sizeof c);
    c[0] = 0x01 | 0x02 | 0x04 | 0x08;
    c[1] = 0x04 | 0x10;
    c[10] = 0x05; c[21] = 0x05;                 // triggers off
    c[44] = 0; c[45] = 0; c[46] = 64;           // back to a dim blue
    ok &= pad_write(p, c);
    out("%s\n", ok ? "sent" : "WRITE FAILED");
}

// ---------------------------------------------------------------- audio

static IMMDevice *pad_render;

static void probe_audio(Pad *p) {
    IMMDeviceEnumerator *en;
    if (FAILED(CoCreateInstance(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &IID_IMMDeviceEnumerator, (void **)&en))) {
        out("AUDIO no MMDevice enumerator\n");
        return;
    }
    for (int flow = 0; flow < 2; flow++) {
        IMMDeviceCollection *col;
        IMMDeviceEnumerator_EnumAudioEndpoints(en, flow ? eCapture : eRender, DEVICE_STATE_ACTIVE, &col);
        UINT n = 0;
        IMMDeviceCollection_GetCount(col, &n);
        for (UINT i = 0; i < n; i++) {
            IMMDevice *d;
            IPropertyStore *ps;
            IMMDeviceCollection_Item(col, i, &d);
            IMMDevice_OpenPropertyStore(d, STGM_READ, &ps);
            PROPVARIANT name, desc, fmt, cont, path;
            PropVariantInit(&name); PropVariantInit(&desc); PropVariantInit(&fmt); PropVariantInit(&cont); PropVariantInit(&path);
            IPropertyStore_GetValue(ps, &PKEY_Device_FriendlyName, &name);
            IPropertyStore_GetValue(ps, &PKEY_Device_DeviceDesc, &desc);
            IPropertyStore_GetValue(ps, &PKEY_AudioEngine_DeviceFormat, &fmt);
            IPropertyStore_GetValue(ps, (const PROPERTYKEY *)&DEVPKEY_Device_ContainerId, &cont);
            const PROPERTYKEY path_key = {{0x78C34FC8, 0x104A, 0x4ACA, {0x9E, 0xA4, 0x52, 0x4D, 0x52, 0x99, 0x6E, 0x57}}, 256};
            IPropertyStore_GetValue(ps, &path_key, &path);
            int ch = fmt.vt == VT_BLOB && fmt.blob.cbSize >= sizeof(WAVEFORMATEX) ? ((WAVEFORMATEX *)fmt.blob.pBlobData)->nChannels : 0;
            char cs[64] = "none";
            if (cont.vt == VT_CLSID) guid_str(cont.puuid, cs);
            int is_pad = (desc.vt == VT_LPWSTR && wcsstr(desc.pwszVal, L"DualSense")) || (name.vt == VT_LPWSTR && wcsstr(name.pwszVal, L"DualSense"));
            int linked = p && p->has_container && cont.vt == VT_CLSID && IsEqualGUID(cont.puuid, &p->container);
            out("%s %-9s \"%ls\" (%ls), %d channels, container %s%s%s\n", is_pad ? "AUDIO*" : "AUDIO ",
                flow ? "input" : "output", name.vt == VT_LPWSTR ? name.pwszVal : L"?", desc.vt == VT_LPWSTR ? desc.pwszVal : L"?",
                ch, cs, linked ? "  <- linked to the pad" : "", path.vt == VT_LPWSTR ? "" : "");
            if (path.vt == VT_LPWSTR) out("       device path %ls\n", path.pwszVal);
            if (is_pad && !flow && !pad_render) { pad_render = d; IMMDevice_AddRef(d); }
            IPropertyStore_Release(ps);
            IMMDevice_Release(d);
        }
        IMMDeviceCollection_Release(col);
    }
    IMMDeviceEnumerator_Release(en);
}

static float pulse(double s) { return s >= 0 && s < 0.12 ? 0.9 * sin(2 * M_PI * 160 * s) * sin(M_PI * s / 0.12) : 0; }

// What a game that found the pad's sound device would do: speaker on 1-2, haptics on 3-4.
static void play_on_pad(void) {
    if (!pad_render) { out("PLAY no sound device named DualSense\n"); return; }
    IAudioClient *ac;
    WAVEFORMATEX *mix;
    if (FAILED(IMMDevice_Activate(pad_render, &IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&ac)) || FAILED(IAudioClient_GetMixFormat(ac, &mix))) {
        out("PLAY could not open the DualSense sound device\n");
        return;
    }
    out("PLAY mix format %lu Hz, %u channels; chime 0-2 s, haptics left 2.5 s, right 3.8 s, both 5.1 s ... ", mix->nSamplesPerSec, mix->nChannels);
    HRESULT hr = IAudioClient_Initialize(ac, AUDCLNT_SHAREMODE_SHARED, 0, 2000000, 0, mix, NULL);
    IAudioRenderClient *rc;
    UINT32 size;
    if (FAILED(hr) || FAILED(IAudioClient_GetBufferSize(ac, &size)) || FAILED(IAudioClient_GetService(ac, &IID_IAudioRenderClient, (void **)&rc))) {
        out("FAILED (0x%08lx)\n", hr);
        return;
    }
    IAudioClient_Start(ac);
    int ch = mix->nChannels, rate = mix->nSamplesPerSec;
    // Where the haptics go: the surround (back) left/right speakers, as on the pad's USB device.
    DWORD mask = mix->wFormatTag == WAVE_FORMAT_EXTENSIBLE ? ((WAVEFORMATEXTENSIBLE *)mix)->dwChannelMask : 0;
    int hl = -1, hr_ = -1, idx = 0;
    for (DWORD bit = 1; bit && idx < ch; bit <<= 1) if (mask & bit) {
        if (bit == SPEAKER_BACK_LEFT || bit == SPEAKER_SIDE_LEFT) { if (hl < 0) hl = idx; }
        if (bit == SPEAKER_BACK_RIGHT || bit == SPEAKER_SIDE_RIGHT) { if (hr_ < 0) hr_ = idx; }
        idx++;
    }
    out("channel mask 0x%lx, haptics on channels %d and %d ... ", mask, hl + 1, hr_ + 1);
    long t = 0;
    while (t < rate * 6.5) {
        UINT32 pad;
        IAudioClient_GetCurrentPadding(ac, &pad);
        UINT32 n = size - pad;
        BYTE *buf;
        if (n && SUCCEEDED(IAudioRenderClient_GetBuffer(rc, n, &buf))) {
            float *o = (float *)buf;              // the shared mix format is 32-bit float
            for (UINT32 i = 0; i < n; i++, t++) {
                double s = (double)t / rate;
                double local = fmod(s, 0.66);
                float m = s < 2 ? 0.4 * fmin(1, local / 0.01) * exp(-local * 4) * sin(2 * M_PI * (s < 0.66 ? 523.25 : s < 1.32 ? 659.25 : 783.99) * s) : 0;
                float l = 0, r = 0;
                for (int k = 0; k < 3; k++) { l += pulse(s - 2.5 - 0.3 * k); r += pulse(s - 3.8 - 0.3 * k); float b = pulse(s - 5.1 - 0.3 * k); l += b; r += b; }
                for (int c = 0; c < ch; c++) o[i * ch + c] = c < 2 ? m : c == hl ? l : c == hr_ ? r : 0;
            }
            IAudioRenderClient_ReleaseBuffer(rc, n, 0);
        }
        Sleep(10);
    }
    Sleep(300);
    IAudioClient_Stop(ac);
    out("done%s\n", hl < 0 ? " (no surround channels: no haptics through this device)" : "");
}

int main(void) {
    log_file = fopen("C:\\dsprobe.txt", "w");
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    out("dsprobe: a DualSense as Windows programs in Wine see it\n\n");
    Pad p = {0};
    // Wine adds the raw pad a moment after its gamepad copy: wait for it.
    int have = 0;
    for (int i = 0; i < 20 && !have; i++) { have = find_pad(&p, 1); if (!have) Sleep(500); }
    memset(&p, 0, sizeof p);
    have = find_pad(&p, 0);
    if (have) { probe_input(&p); probe_output(&p); }
    else out("HID  no raw DualSense (one that takes output reports) found\n");
    for (DWORD i = 0; i < 4; i++) {
        XINPUT_STATE s;
        if (XInputGetState(i, &s) == ERROR_SUCCESS) out("XINPUT slot %lu connected (Wine shows the pad as an Xbox pad here too)\n", i);
    }
    out("\n");
    probe_audio(have ? &p : NULL);
    out("\n");
    play_on_pad();
    out("\nSummary: HID %s, games see it on %s, pad container %s, sound device %s.\n", have ? "found" : "missing",
        have ? (p.bt ? "Bluetooth" : "a USB cable") : "-", have && p.has_container ? "set" : "missing", pad_render ? "found" : "missing");
    if (log_file) fclose(log_file);
    return 0;
}
