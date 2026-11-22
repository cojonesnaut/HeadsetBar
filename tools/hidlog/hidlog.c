// hidlog: logs HID reports exchanged between a process and Corsair (0x1b1c) devices.
// Load into a process with DYLD_INSERT_LIBRARIES; output goes to $HIDLOG_PATH (default /tmp/hidlog.txt).
#include <IOKit/hid/IOHIDDevice.h>
#include <IOKit/hid/IOHIDKeys.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/time.h>

static FILE *out;
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;

__attribute__((constructor)) static void init(void) {
    const char *p = getenv("HIDLOG_PATH");
    out = fopen(p ? p : "/tmp/hidlog.txt", "a");
    if (out) { fprintf(out, "# hidlog attached\n"); fflush(out); }
}

static int prop(IOHIDDeviceRef d, CFStringRef key) {
    int v = 0;
    CFTypeRef n = IOHIDDeviceGetProperty(d, key);
    if (n && CFGetTypeID(n) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)n, kCFNumberIntType, &v);
    return v;
}

static void lg(const char *dir, IOHIDDeviceRef d, IOHIDReportType t, CFIndex id, const uint8_t *b, CFIndex len, IOReturn rc) {
    if (!out || !d || prop(d, CFSTR(kIOHIDVendorIDKey)) != 0x1b1c) return;
    struct timeval tv; gettimeofday(&tv, NULL);
    const char *ts = t == kIOHIDReportTypeInput ? "in" : t == kIOHIDReportTypeOutput ? "out" : "feat";
    pthread_mutex_lock(&mu);
    fprintf(out, "%ld.%03d %s pid=%04x type=%s id=%02lx len=%ld rc=%x :", (long)tv.tv_sec, (int)(tv.tv_usec / 1000), dir,
            prop(d, CFSTR(kIOHIDProductIDKey)), ts, (long)id, (long)len, rc);
    for (CFIndex i = 0; i < len && b; i++) fprintf(out, " %02x", b[i]);
    fputc('\n', out); fflush(out);
    pthread_mutex_unlock(&mu);
}

static IOReturn h_SetReport(IOHIDDeviceRef d, IOHIDReportType t, CFIndex id, const uint8_t *r, CFIndex len) {
    IOReturn rc = IOHIDDeviceSetReport(d, t, id, r, len);
    lg("SET", d, t, id, r, len, rc);
    return rc;
}

static IOReturn h_GetReport(IOHIDDeviceRef d, IOHIDReportType t, CFIndex id, uint8_t *r, CFIndex *len) {
    IOReturn rc = IOHIDDeviceGetReport(d, t, id, r, len);
    lg("GET", d, t, id, r, len ? *len : 0, rc);
    return rc;
}

typedef struct { IOHIDReportCallback cb; void *ctx; } Tramp;

static void tramp(void *ctx, IOReturn rc, void *sender, IOHIDReportType t, uint32_t id, uint8_t *r, CFIndex len) {
    Tramp *tr = ctx;
    lg("RECV", (IOHIDDeviceRef)sender, t, id, r, len, rc);
    if (tr->cb) tr->cb(tr->ctx, rc, sender, t, id, r, len);
}

static void h_RegisterInput(IOHIDDeviceRef d, uint8_t *r, CFIndex len, IOHIDReportCallback cb, void *ctx) {
    if (!cb) { IOHIDDeviceRegisterInputReportCallback(d, r, len, cb, ctx); return; }
    Tramp *tr = malloc(sizeof *tr);  // leaked intentionally; lives as long as the registration
    tr->cb = cb; tr->ctx = ctx;
    IOHIDDeviceRegisterInputReportCallback(d, r, len, tramp, tr);
}

#define INTERPOSE(n, o) \
    __attribute__((used)) static struct { const void *r, *o; } _ip_##o __attribute__((section("__DATA,__interpose"))) = { (const void *)n, (const void *)o };
INTERPOSE(h_SetReport, IOHIDDeviceSetReport)
INTERPOSE(h_GetReport, IOHIDDeviceGetReport)
INTERPOSE(h_RegisterInput, IOHIDDeviceRegisterInputReportCallback)
