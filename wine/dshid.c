// dshid.sys: in a Wine bottle, shows a DualSense connected over Bluetooth as one connected by USB cable.
//
// Many Windows games send haptics and speaker sound only to a pad on a cable. Over Bluetooth they keep to
// rumble, on Windows as here. This HID minidriver takes the place of Wine's winehid.sys for the pad and
// translates between the two: games get the pad's USB report descriptor and its 64-byte USB input
// reports, and the 48-byte USB output reports they send go out as Bluetooth reports with the checksum
// the pad requires. Haptics and speaker sound then go to the pad's sound device, as with a cable;
// dualsense-bt serve carries them over Bluetooth.
//
// A pad that is in fact on a cable, or a bottle where Wine does not pass the pad through raw, is left
// alone: the driver then forwards everything unchanged.
#include <stdarg.h>
#include "ntstatus.h"
#define WIN32_NO_STATUS
#include "windef.h"
#include "winternl.h"
#include "winioctl.h"
#include "ddk/wdm.h"
#include "ddk/hidport.h"
#include "ddk/hidclass.h"

#ifndef STATUS_CONTINUE_COMPLETION
#define STATUS_CONTINUE_COMPLETION STATUS_SUCCESS
#endif

// The pad's report descriptor on a USB cable, as macOS reads it (054C:0CE6).
static const UCHAR usb_descriptor[] = {
    0x05, 0x01, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35,
    0x09, 0x33, 0x09, 0x34, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x06, 0x81, 0x02, 0x06,
    0x00, 0xff, 0x09, 0x20, 0x95, 0x01, 0x81, 0x02, 0x05, 0x01, 0x09, 0x39, 0x15, 0x00, 0x25, 0x07,
    0x35, 0x00, 0x46, 0x3b, 0x01, 0x65, 0x14, 0x75, 0x04, 0x95, 0x01, 0x81, 0x42, 0x65, 0x00, 0x05,
    0x09, 0x19, 0x01, 0x29, 0x0f, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x0f, 0x81, 0x02, 0x06,
    0x00, 0xff, 0x09, 0x21, 0x95, 0x0d, 0x81, 0x02, 0x06, 0x00, 0xff, 0x09, 0x22, 0x15, 0x00, 0x26,
    0xff, 0x00, 0x75, 0x08, 0x95, 0x34, 0x81, 0x02, 0x85, 0x02, 0x09, 0x23, 0x95, 0x2f, 0x91, 0x02,
    0x85, 0x05, 0x09, 0x33, 0x95, 0x28, 0xb1, 0x02, 0x85, 0x08, 0x09, 0x34, 0x95, 0x2f, 0xb1, 0x02,
    0x85, 0x09, 0x09, 0x24, 0x95, 0x13, 0xb1, 0x02, 0x85, 0x0a, 0x09, 0x25, 0x95, 0x1a, 0xb1, 0x02,
    0x85, 0x0b, 0x09, 0x41, 0x95, 0x29, 0xb1, 0x02, 0x85, 0x0c, 0x09, 0x42, 0x95, 0x29, 0xb1, 0x02,
    0x85, 0x20, 0x09, 0x26, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0x21, 0x09, 0x27, 0x95, 0x04, 0xb1, 0x02,
    0x85, 0x22, 0x09, 0x40, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0x80, 0x09, 0x28, 0x95, 0x3f, 0xb1, 0x02,
    0x85, 0x81, 0x09, 0x29, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0x82, 0x09, 0x2a, 0x95, 0x09, 0xb1, 0x02,
    0x85, 0x83, 0x09, 0x2b, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0x84, 0x09, 0x2c, 0x95, 0x3f, 0xb1, 0x02,
    0x85, 0x85, 0x09, 0x2d, 0x95, 0x02, 0xb1, 0x02, 0x85, 0xa0, 0x09, 0x2e, 0x95, 0x01, 0xb1, 0x02,
    0x85, 0xe0, 0x09, 0x2f, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0xf0, 0x09, 0x30, 0x95, 0x3f, 0xb1, 0x02,
    0x85, 0xf1, 0x09, 0x31, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0xf2, 0x09, 0x32, 0x95, 0x0f, 0xb1, 0x02,
    0x85, 0xf4, 0x09, 0x35, 0x95, 0x3f, 0xb1, 0x02, 0x85, 0xf5, 0x09, 0x36, 0x95, 0x03, 0xb1, 0x02,
    0xc0
};

enum { UNKNOWN, BLUETOOTH, PASS };   // what sits below: not looked yet, a raw Bluetooth pad, anything else

typedef struct {
    LONG mode;
    LONG seq;          // Bluetooth output sequence, 0-15
    LONG woken;        // asked for the calibration once, which puts the pad (and Wine) in full reports
} PAD;

static DEVICE_OBJECT *lower(DEVICE_OBJECT *d) { return ((HID_DEVICE_EXTENSION *)d->DeviceExtension)->NextDeviceObject; }
static PAD *pad(DEVICE_OBJECT *d) { return ((HID_DEVICE_EXTENSION *)d->DeviceExtension)->MiniDeviceExtension; }

static ULONG crc32(UCHAR seed, const UCHAR *p, ULONG n) {
    ULONG c = 0xFFFFFFFF;
    for (ULONG i = 0; i <= n; i++) {
        c ^= i ? p[i - 1] : seed;
        for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320 & -(c & 1));
    }
    return ~c;
}

// Sends an internal HID request to the driver below and waits for it. The packet or buffer goes where
// Wine's hidclass puts it (the IRP's UserBuffer).
static NTSTATUS ask_lower(DEVICE_OBJECT *d, ULONG code, void *buf, ULONG len, ULONG_PTR *got) {
    KEVENT done;
    IO_STATUS_BLOCK io = {0};
    KeInitializeEvent(&done, NotificationEvent, FALSE);
    IRP *irp = IoBuildDeviceIoControlRequest(code, lower(d), NULL, 0, buf, len, TRUE, &done, &io);
    if (!irp) return STATUS_NO_MEMORY;
    NTSTATUS s = IoCallDriver(lower(d), irp);
    if (s == STATUS_PENDING) { KeWaitForSingleObject(&done, Executive, KernelMode, FALSE, NULL); s = io.Status; }
    if (got) *got = io.Information;
    return s;
}

// A raw Bluetooth DualSense has input report 0x31 in its descriptor; on a cable, or as Wine's own
// gamepad description, it does not.
static LONG look_below(DEVICE_OBJECT *d) {
    PAD *p = pad(d);
    if (p->mode != UNKNOWN) return p->mode;
    HID_DESCRIPTOR hd = {0};
    LONG mode = PASS;
    if (!ask_lower(d, IOCTL_HID_GET_DEVICE_DESCRIPTOR, &hd, sizeof hd, NULL) && hd.DescriptorList[0].wReportLength) {
        ULONG n = hd.DescriptorList[0].wReportLength;
        UCHAR *r = ExAllocatePool(NonPagedPool, n);
        ULONG_PTR got = 0;
        if (r && !ask_lower(d, IOCTL_HID_GET_REPORT_DESCRIPTOR, r, n, &got))
            for (ULONG i = 0; i + 1 < got; i++)
                if (r[i] == 0x85 && r[i + 1] == 0x31) { mode = BLUETOOTH; break; }
        if (r) ExFreePool(r);
    }
    InterlockedCompareExchange(&p->mode, mode, UNKNOWN);
    return p->mode;
}

// Bluetooth feature reports the pad also has on a cable, with the same length.
static BOOLEAN shared_feature(UCHAR id) {
    static const UCHAR ids[] = {0x05, 0x08, 0x09, 0x0B, 0x20, 0x22, 0x80, 0x81, 0x82, 0x83, 0xF0, 0xF1, 0xF2, 0xF4};
    for (int i = 0; i < (int)sizeof ids; i++) if (ids[i] == id) return TRUE;
    return FALSE;
}

static void wake(DEVICE_OBJECT *d) {
    // Wine shows a Bluetooth DualSense's first reports in the short form until a program reads a feature
    // report; reading the calibration ends that, and also switches the pad itself to full reports.
    if (InterlockedExchange(&pad(d)->woken, 1)) return;
    UCHAR cal[41] = {0x05};
    HID_XFER_PACKET pk = {cal, sizeof cal, 0x05};
    ask_lower(d, IOCTL_HID_GET_FEATURE, &pk, sizeof pk, NULL);
}

// A Bluetooth input report as the USB report 0x01 (64 bytes). Returns its length, 0 to drop it.
static ULONG to_usb_input(const UCHAR *bt, ULONG n, UCHAR *usb, ULONG room) {
    if (room < 64) return 0;
    memset(usb, 0, 64);
    usb[0] = 0x01;
    if (bt[0] == 0x31 && n >= 65) {
        memcpy(usb + 1, bt + 2, 63);       // the same 63 bytes, after the Bluetooth sequence byte
        return 64;
    }
    if (bt[0] == 0x01 && n >= 10) {        // short form: X Y Z Rz Buttons[3] L2 R2
        usb[1] = bt[1]; usb[2] = bt[2]; usb[3] = bt[3]; usb[4] = bt[4];
        usb[5] = bt[8]; usb[6] = bt[9];
        usb[8] = bt[5]; usb[9] = bt[6]; usb[10] = bt[7];
        return 64;
    }
    return 0;
}

// ---------------------------------------------------------------- reading input

typedef struct { void *user; ULONG room; UCHAR buf[600]; } READ;

static NTSTATUS NTAPI read_done(DEVICE_OBJECT *d, IRP *irp, void *ctx) {
    READ *r = ctx;
    irp->UserBuffer = r->user;
    if (NT_SUCCESS(irp->IoStatus.Status)) {
        ULONG n = to_usb_input(r->buf, (ULONG)irp->IoStatus.Information, r->user, r->room);
        irp->IoStatus.Information = n;
        if (!n) irp->IoStatus.Status = STATUS_DEVICE_DATA_ERROR;   // hidclass drops it and reads again
    }
    ExFreePool(r);
    if (irp->PendingReturned) IoMarkIrpPending(irp);
    return STATUS_CONTINUE_COMPLETION;
}

static NTSTATUS read_report(DEVICE_OBJECT *d, IRP *irp) {
    IO_STACK_LOCATION *st = IoGetCurrentIrpStackLocation(irp);
    wake(d);
    READ *r = ExAllocatePool(NonPagedPool, sizeof *r);
    if (!r) { irp->IoStatus.Status = STATUS_NO_MEMORY; IoCompleteRequest(irp, IO_NO_INCREMENT); return STATUS_NO_MEMORY; }
    r->user = irp->UserBuffer;
    r->room = st->Parameters.DeviceIoControl.OutputBufferLength;
    IoCopyCurrentIrpStackLocationToNext(irp);
    IoGetNextIrpStackLocation(irp)->Parameters.DeviceIoControl.OutputBufferLength = sizeof r->buf;
    irp->UserBuffer = r->buf;
    IoSetCompletionRoutine(irp, read_done, r, TRUE, TRUE, TRUE);
    return IoCallDriver(lower(d), irp);
}

// ---------------------------------------------------------------- the rest, answered at once

static NTSTATUS finish(IRP *irp, NTSTATUS s, ULONG_PTR info) {
    irp->IoStatus.Status = s;
    irp->IoStatus.Information = info;
    IoCompleteRequest(irp, IO_NO_INCREMENT);
    return s;
}

static NTSTATUS translated(DEVICE_OBJECT *d, IRP *irp, ULONG code) {
    IO_STACK_LOCATION *st = IoGetCurrentIrpStackLocation(irp);
    HID_XFER_PACKET *pk = irp->UserBuffer;
    PAD *p = pad(d);
    UCHAR bt[80];
    ULONG_PTR got = 0;
    NTSTATUS s;

    switch (code) {
    case IOCTL_HID_GET_DEVICE_DESCRIPTOR: {
        HID_DESCRIPTOR *hd = irp->UserBuffer;
        if (st->Parameters.DeviceIoControl.OutputBufferLength < sizeof *hd) return finish(irp, STATUS_BUFFER_TOO_SMALL, 0);
        hd->bLength = sizeof *hd; hd->bDescriptorType = 0x21; hd->bcdHID = 0x0111; hd->bCountry = 0; hd->bNumDescriptors = 1;
        hd->DescriptorList[0].bReportType = 0x22; hd->DescriptorList[0].wReportLength = sizeof usb_descriptor;
        return finish(irp, STATUS_SUCCESS, sizeof *hd);
    }
    case IOCTL_HID_GET_REPORT_DESCRIPTOR:
        if (st->Parameters.DeviceIoControl.OutputBufferLength < sizeof usb_descriptor) return finish(irp, STATUS_BUFFER_TOO_SMALL, 0);
        memcpy(irp->UserBuffer, usb_descriptor, sizeof usb_descriptor);
        return finish(irp, STATUS_SUCCESS, sizeof usb_descriptor);

    case IOCTL_HID_WRITE_REPORT:
    case IOCTL_HID_SET_OUTPUT_REPORT:
        if (pk->reportId != 0x02 || pk->reportBufferLen < 48) break;
        // USB 0x02: id + 47 bytes of settings. Bluetooth 0x31: id, sequence, tag 0x10, the same 47 bytes,
        // 24 spare, and a CRC-32 seeded with 0xA2 over everything before it.
        memset(bt, 0, 78);
        bt[0] = 0x31;
        bt[1] = (UCHAR)((InterlockedIncrement(&p->seq) & 15) << 4);
        bt[2] = 0x10;
        memcpy(bt + 3, pk->reportBuffer + 1, 47);
        ULONG c = crc32(0xA2, bt, 74);
        bt[74] = c; bt[75] = c >> 8; bt[76] = c >> 16; bt[77] = c >> 24;
        {
            HID_XFER_PACKET out = {bt, 78, 0x31};
            s = ask_lower(d, code, &out, sizeof out, NULL);
        }
        return finish(irp, s, NT_SUCCESS(s) ? pk->reportBufferLen : 0);

    case IOCTL_HID_GET_INPUT_REPORT:
        if (pk->reportId != 0x01) break;
        {
            UCHAR in[80] = {0x31};
            HID_XFER_PACKET q = {in, 78, 0x31};
            s = ask_lower(d, code, &q, sizeof q, &got);
            if (!NT_SUCCESS(s)) return finish(irp, s, 0);
            ULONG n = to_usb_input(in, q.reportBufferLen, pk->reportBuffer, pk->reportBufferLen);
            if (!n) return finish(irp, STATUS_DEVICE_DATA_ERROR, 0);
            pk->reportBufferLen = n;
            return finish(irp, STATUS_SUCCESS, n);
        }

    case IOCTL_HID_GET_FEATURE:
        if (shared_feature(pk->reportId)) break;
        // Features only a cable has: there is nothing to read over Bluetooth.
        memset(pk->reportBuffer, 0, pk->reportBufferLen);
        pk->reportBuffer[0] = pk->reportId;
        return finish(irp, STATUS_SUCCESS, pk->reportBufferLen);

    case IOCTL_HID_SET_FEATURE:
        if (!shared_feature(pk->reportId)) return finish(irp, STATUS_SUCCESS, pk->reportBufferLen);
        if (pk->reportBufferLen < 5 || pk->reportBufferLen > 64) break;
        {
            // Over Bluetooth a feature report sent to the pad ends in a CRC-32 seeded with 0x53.
            UCHAR f[64];
            ULONG n = pk->reportBufferLen;
            memcpy(f, pk->reportBuffer, n);
            ULONG c = crc32(0x53, f, n - 4);
            f[n - 4] = c; f[n - 3] = c >> 8; f[n - 2] = c >> 16; f[n - 1] = c >> 24;
            HID_XFER_PACKET out = {f, n, pk->reportId};
            s = ask_lower(d, code, &out, sizeof out, NULL);
            return finish(irp, s, NT_SUCCESS(s) ? n : 0);
        }
    }
    IoSkipCurrentIrpStackLocation(irp);
    return IoCallDriver(lower(d), irp);
}

static NTSTATUS NTAPI internal_ioctl(DEVICE_OBJECT *d, IRP *irp) {
    ULONG code = IoGetCurrentIrpStackLocation(irp)->Parameters.DeviceIoControl.IoControlCode;
    if (look_below(d) == BLUETOOTH) {
        if (code == IOCTL_HID_READ_REPORT) return read_report(d, irp);
        return translated(d, irp, code);
    }
    IoSkipCurrentIrpStackLocation(irp);
    return IoCallDriver(lower(d), irp);
}

static NTSTATUS NTAPI pnp(DEVICE_OBJECT *d, IRP *irp) {
    IoSkipCurrentIrpStackLocation(irp);
    return IoCallDriver(lower(d), irp);
}

static NTSTATUS NTAPI add_device(DRIVER_OBJECT *drv, DEVICE_OBJECT *d) {
    PAD *p = pad(d);
    p->mode = UNKNOWN; p->seq = 0; p->woken = 0;
    return STATUS_SUCCESS;
}

NTSTATUS NTAPI DriverEntry(DRIVER_OBJECT *drv, UNICODE_STRING *path) {
    drv->MajorFunction[IRP_MJ_INTERNAL_DEVICE_CONTROL] = internal_ioctl;
    drv->MajorFunction[IRP_MJ_PNP] = pnp;
    drv->DriverExtension->AddDevice = add_device;
    HID_MINIDRIVER_REGISTRATION reg = {1, drv, path, sizeof(PAD), FALSE};
    return HidRegisterMinidriver(&reg);
}
