// HeadsetBarAudio.driver — a CoreAudio AudioServerPlugIn that publishes one virtual
// stereo output device, "HS80 EQ (HeadsetBar)".
//
// Everything apps play to it is (after the device's own volume/mute) written into a
// shared-memory ring buffer provided by the HeadsetBar audio helper (Mach service
// HB_SERVICE_NAME). The helper applies the EQ and plays the result on the real headset.
// No input streams exist, so nothing ever records anything.
//
// Audio the helper itself plays to this device is dropped: it would loop straight back into
// the ring (helper → device → ring → helper) and smear everything into a buzz.

#include <CoreAudio/AudioServerPlugIn.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <os/log.h>
#include <string.h>
#include <pthread.h>
#include <stdatomic.h>
#include <xpc/xpc.h>

#include "HBRingLayout.h"

// MARK: - Constants

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,
    kObjectID_Device = 2,
    kObjectID_Stream = 3,
    kObjectID_Volume = 4,
    kObjectID_Mute = 5,
};

#define kDeviceName      "HS80 EQ (HeadsetBar)"
#define kDeviceUID       "local.headsetbar.eq.device"
#define kDeviceModelUID  "local.headsetbar.eq.model"
#define kManufacturer    "HeadsetBar"
#define kSampleRate      48000.0
#define kChannels        2
#define kZeroTSPeriod    16384
#define kMinDB           -64.0f
#define kMaxDB           0.0f

static os_log_t gLog;

// MARK: - State

static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gStateMutex = PTHREAD_MUTEX_INITIALIZER;
static UInt32 gRefCount = 0;

static _Atomic float gVolumeScalar = 1.0f;
static _Atomic float gVolumeGain = 1.0f;  // linear gain derived from the volume
static _Atomic int gMuted = 0;
static _Atomic int gStreamActive = 1;

static UInt32 gIORunning = 0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gNumberTimeStamps = 0;

// Ring shared with the helper. Swapped atomically; old mappings are intentionally never
// unmapped so the real-time thread can't touch freed memory.
static _Atomic(struct HBRing *) gRing = NULL;
static xpc_connection_t gConnection = NULL;
static dispatch_queue_t gQueue = NULL;

// IO clients (apps playing to the device), to recognise the helper among them.
#define kMaxClients 64
static struct { UInt32 client; pid_t pid; } gClients[kMaxClients];
static UInt32 gClientCount = 0;     // guarded by gStateMutex
static pid_t gHelperPID = 0;        // guarded by gStateMutex
static _Atomic int64_t gHelperClient = -1;  // read on the IO thread; -1 = helper isn't a client
static float gLastGain = 1.0f;      // IO thread only: gain at the end of the previous cycle

// Call with gStateMutex held.
static void UpdateHelperClient(void) {
    int64_t found = -1;
    for (UInt32 i = 0; i < gClientCount && gHelperPID > 0; i++)
        if (gClients[i].pid == gHelperPID) { found = gClients[i].client; break; }
    atomic_store(&gHelperClient, found);
}

static void SetHelperPID(pid_t pid) {
    pthread_mutex_lock(&gStateMutex);
    gHelperPID = pid;
    UpdateHelperClient();
    pthread_mutex_unlock(&gStateMutex);
}

// MARK: - Helper connection

static void SendIOState(int running);

static void RequestRing(void) {
    if (!gConnection) return;
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(msg, "op", "hello");
    xpc_connection_send_message_with_reply(gConnection, msg, gQueue, ^(xpc_object_t reply) {
        if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY) return;
        xpc_object_t shm = xpc_dictionary_get_value(reply, "ring");
        if (!shm || xpc_get_type(shm) != XPC_TYPE_SHMEM) return;
        void *addr = NULL;
        size_t size = xpc_shmem_map(shm, &addr);
        if (!size || !addr) return;
        if (!hb_ring_valid((struct HBRing *)addr, size)) {
            os_log_error(gLog, "helper sent an invalid ring");
            return;
        }
        atomic_store(&gRing, (struct HBRing *)addr);
        if (gConnection) SetHelperPID(xpc_connection_get_pid(gConnection));
        os_log(gLog, "connected to helper ring (%zu bytes)", size);
    });
    xpc_release(msg);
}

static void EnsureConnection(void) {
    if (gConnection) return;
    gConnection = xpc_connection_create_mach_service(HB_SERVICE_NAME, gQueue, 0);
    xpc_connection_set_event_handler(gConnection, ^(xpc_object_t event) {
        if (event == XPC_ERROR_CONNECTION_INTERRUPTED) {
            // Helper restarted: it has a new ring (and a new pid) now.
            atomic_store(&gRing, NULL);
            SetHelperPID(0);
            RequestRing();
            pthread_mutex_lock(&gStateMutex);
            int running = gIORunning > 0;
            pthread_mutex_unlock(&gStateMutex);
            if (running) SendIOState(1);
        } else if (event == XPC_ERROR_CONNECTION_INVALID) {
            atomic_store(&gRing, NULL);
            SetHelperPID(0);
            if (gConnection) { xpc_release(gConnection); gConnection = NULL; }
        }
    });
    xpc_connection_activate(gConnection);
    RequestRing();
}

static void SendIOState(int running) {
    if (!gConnection) return;
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(msg, "op", "io");
    xpc_dictionary_set_bool(msg, "running", running);
    xpc_connection_send_message(gConnection, msg);
    xpc_release(msg);
}

// MARK: - Volume curve (linear in dB; scalar 0 = silent)

static Float32 ScalarToDB(Float32 s) {
    if (s <= 0) return kMinDB;
    if (s >= 1) return kMaxDB;
    return kMinDB + (kMaxDB - kMinDB) * s;
}

static Float32 DBToScalar(Float32 db) {
    if (db <= kMinDB) return 0;
    if (db >= kMaxDB) return 1;
    return (db - kMinDB) / (kMaxDB - kMinDB);
}

static void SetVolumeScalar(Float32 s) {
    if (s < 0) s = 0;
    if (s > 1) s = 1;
    atomic_store(&gVolumeScalar, s);
    atomic_store(&gVolumeGain, s <= 0 ? 0.0f : powf(10.0f, ScalarToDB(s) / 20.0f));
}

// MARK: - Property helpers

#define WRITE_VALUE(type, value)                                                     \
    do {                                                                             \
        if (outData) {                                                               \
            if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError;\
            *(type *)outData = (value);                                              \
        }                                                                            \
        *outDataSize = sizeof(type);                                                 \
        return kAudioHardwareNoError;                                                \
    } while (0)

static OSStatus WriteIDs(const AudioObjectID *ids, UInt32 count, UInt32 inDataSize, UInt32 *outDataSize, void *outData) {
    if (!outData) { *outDataSize = count * sizeof(AudioObjectID); return kAudioHardwareNoError; }
    UInt32 n = inDataSize / sizeof(AudioObjectID);
    if (n > count) n = count;
    for (UInt32 i = 0; i < n; i++) ((AudioObjectID *)outData)[i] = ids[i];
    *outDataSize = n * sizeof(AudioObjectID);
    return kAudioHardwareNoError;
}

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription f = {0};
    f.mSampleRate = kSampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = 4 * kChannels;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = 4 * kChannels;
    f.mChannelsPerFrame = kChannels;
    f.mBitsPerChannel = 32;
    return f;
}

// One function answers both "how big?" (outData == NULL) and "give me the data".
static OSStatus GetProperty(AudioObjectID obj, const AudioObjectPropertyAddress *a, UInt32 qSize, const void *qData,
                            UInt32 inDataSize, UInt32 *outDataSize, void *outData) {
    switch (obj) {
    case kObjectID_PlugIn:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE_VALUE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE_VALUE(AudioClassID, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: WRITE_VALUE(AudioObjectID, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: WRITE_VALUE(CFStringRef, CFSTR(kManufacturer));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: {
            AudioObjectID ids[] = {kObjectID_Device};
            return WriteIDs(ids, 1, inDataSize, outDataSize, outData);
        }
        case kAudioPlugInPropertyBoxList: return WriteIDs(NULL, 0, inDataSize, outDataSize, outData);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            AudioObjectID result = kAudioObjectUnknown;
            if (qSize == sizeof(CFStringRef) && qData && *(CFStringRef *)qData
                && CFStringCompare(*(CFStringRef *)qData, CFSTR(kDeviceUID), 0) == kCFCompareEqualTo)
                result = kObjectID_Device;
            WRITE_VALUE(AudioObjectID, result);
        }
        case kAudioPlugInPropertyTranslateUIDToBox: WRITE_VALUE(AudioObjectID, kAudioObjectUnknown);
        case kAudioPlugInPropertyResourceBundle: WRITE_VALUE(CFStringRef, CFSTR(""));
        }
        break;

    case kObjectID_Device:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE_VALUE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE_VALUE(AudioClassID, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: WRITE_VALUE(AudioObjectID, kObjectID_PlugIn);
        case kAudioObjectPropertyName: WRITE_VALUE(CFStringRef, CFSTR(kDeviceName));
        case kAudioObjectPropertyManufacturer: WRITE_VALUE(CFStringRef, CFSTR(kManufacturer));
        case kAudioObjectPropertyOwnedObjects: {
            AudioObjectID ids[] = {kObjectID_Stream, kObjectID_Volume, kObjectID_Mute};
            UInt32 n = a->mScope == kAudioObjectPropertyScopeInput ? 0 : 3;
            return WriteIDs(ids, n, inDataSize, outDataSize, outData);
        }
        case kAudioDevicePropertyDeviceUID: WRITE_VALUE(CFStringRef, CFSTR(kDeviceUID));
        case kAudioDevicePropertyModelUID: WRITE_VALUE(CFStringRef, CFSTR(kDeviceModelUID));
        case kAudioDevicePropertyTransportType: WRITE_VALUE(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: {
            AudioObjectID ids[] = {kObjectID_Device};
            return WriteIDs(ids, 1, inDataSize, outDataSize, outData);
        }
        case kAudioDevicePropertyClockDomain: WRITE_VALUE(UInt32, 0);
        case kAudioDevicePropertyDeviceIsAlive: WRITE_VALUE(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: {
            pthread_mutex_lock(&gStateMutex);
            UInt32 running = gIORunning > 0;
            pthread_mutex_unlock(&gStateMutex);
            WRITE_VALUE(UInt32, running);
        }
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            WRITE_VALUE(UInt32, a->mScope == kAudioObjectPropertyScopeInput ? 0 : 1);
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            WRITE_VALUE(UInt32, a->mScope == kAudioObjectPropertyScopeInput ? 0 : 1);
        case kAudioDevicePropertyLatency: WRITE_VALUE(UInt32, 0);
        case kAudioDevicePropertyStreams: {
            AudioObjectID ids[] = {kObjectID_Stream};
            UInt32 n = a->mScope == kAudioObjectPropertyScopeInput ? 0 : 1;
            return WriteIDs(ids, n, inDataSize, outDataSize, outData);
        }
        case kAudioObjectPropertyControlList: {
            AudioObjectID ids[] = {kObjectID_Volume, kObjectID_Mute};
            return WriteIDs(ids, 2, inDataSize, outDataSize, outData);
        }
        case kAudioDevicePropertySafetyOffset: WRITE_VALUE(UInt32, 0);
        case kAudioDevicePropertyNominalSampleRate: WRITE_VALUE(Float64, kSampleRate);
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange r = {kSampleRate, kSampleRate};
            WRITE_VALUE(AudioValueRange, r);
        }
        case kAudioDevicePropertyIsHidden: WRITE_VALUE(UInt32, 0);
        case kAudioDevicePropertyZeroTimeStampPeriod: WRITE_VALUE(UInt32, kZeroTSPeriod);
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            if (!outData) { *outDataSize = 2 * sizeof(UInt32); return kAudioHardwareNoError; }
            if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            ((UInt32 *)outData)[0] = 1;
            ((UInt32 *)outData)[1] = 2;
            *outDataSize = 2 * sizeof(UInt32);
            return kAudioHardwareNoError;
        }
        }
        break;

    case kObjectID_Stream:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE_VALUE(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: WRITE_VALUE(AudioClassID, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: WRITE_VALUE(AudioObjectID, kObjectID_Device);
        case kAudioObjectPropertyOwnedObjects: return WriteIDs(NULL, 0, inDataSize, outDataSize, outData);
        case kAudioStreamPropertyIsActive: WRITE_VALUE(UInt32, (UInt32)atomic_load(&gStreamActive));
        case kAudioStreamPropertyDirection: WRITE_VALUE(UInt32, 0);  // 0 = output
        case kAudioStreamPropertyTerminalType: WRITE_VALUE(UInt32, kAudioStreamTerminalTypeHeadphones);
        case kAudioStreamPropertyStartingChannel: WRITE_VALUE(UInt32, 1);
        case kAudioStreamPropertyLatency: WRITE_VALUE(UInt32, 0);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: WRITE_VALUE(AudioStreamBasicDescription, StreamFormat());
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription d = {StreamFormat(), {kSampleRate, kSampleRate}};
            WRITE_VALUE(AudioStreamRangedDescription, d);
        }
        }
        break;

    case kObjectID_Volume:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE_VALUE(AudioClassID, kAudioLevelControlClassID);
        case kAudioObjectPropertyClass: WRITE_VALUE(AudioClassID, kAudioVolumeControlClassID);
        case kAudioObjectPropertyOwner: WRITE_VALUE(AudioObjectID, kObjectID_Device);
        case kAudioObjectPropertyOwnedObjects: return WriteIDs(NULL, 0, inDataSize, outDataSize, outData);
        case kAudioControlPropertyScope: WRITE_VALUE(AudioObjectPropertyScope, kAudioObjectPropertyScopeOutput);
        case kAudioControlPropertyElement: WRITE_VALUE(AudioObjectPropertyElement, kAudioObjectPropertyElementMain);
        case kAudioLevelControlPropertyScalarValue: WRITE_VALUE(Float32, atomic_load(&gVolumeScalar));
        case kAudioLevelControlPropertyDecibelValue: WRITE_VALUE(Float32, ScalarToDB(atomic_load(&gVolumeScalar)));
        case kAudioLevelControlPropertyDecibelRange: {
            AudioValueRange r = {kMinDB, kMaxDB};
            WRITE_VALUE(AudioValueRange, r);
        }
        case kAudioLevelControlPropertyConvertScalarToDecibels:
            if (outData && inDataSize >= sizeof(Float32)) { *(Float32 *)outData = ScalarToDB(*(Float32 *)outData); }
            *outDataSize = sizeof(Float32);
            return outData && inDataSize < sizeof(Float32) ? kAudioHardwareBadPropertySizeError : kAudioHardwareNoError;
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            if (outData && inDataSize >= sizeof(Float32)) { *(Float32 *)outData = DBToScalar(*(Float32 *)outData); }
            *outDataSize = sizeof(Float32);
            return outData && inDataSize < sizeof(Float32) ? kAudioHardwareBadPropertySizeError : kAudioHardwareNoError;
        }
        break;

    case kObjectID_Mute:
        switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: WRITE_VALUE(AudioClassID, kAudioBooleanControlClassID);
        case kAudioObjectPropertyClass: WRITE_VALUE(AudioClassID, kAudioMuteControlClassID);
        case kAudioObjectPropertyOwner: WRITE_VALUE(AudioObjectID, kObjectID_Device);
        case kAudioObjectPropertyOwnedObjects: return WriteIDs(NULL, 0, inDataSize, outDataSize, outData);
        case kAudioControlPropertyScope: WRITE_VALUE(AudioObjectPropertyScope, kAudioObjectPropertyScopeOutput);
        case kAudioControlPropertyElement: WRITE_VALUE(AudioObjectPropertyElement, kAudioObjectPropertyElementMain);
        case kAudioBooleanControlPropertyValue: WRITE_VALUE(UInt32, (UInt32)atomic_load(&gMuted));
        }
        break;

    default:
        return kAudioHardwareBadObjectError;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - Driver interface

static HRESULT HB_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface);
static ULONG HB_AddRef(void *inDriver);
static ULONG HB_Release(void *inDriver);
static OSStatus HB_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus HB_CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef desc, const AudioServerPlugInClientInfo *ci, AudioObjectID *out) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus HB_DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID dev) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus HB_AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci);
static OSStatus HB_RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci);
static OSStatus HB_PerformConfigChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 action, void *info) { return kAudioHardwareNoError; }
static OSStatus HB_AbortConfigChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 action, void *info) { return kAudioHardwareNoError; }
static Boolean HB_HasProperty(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a);
static OSStatus HB_IsPropertySettable(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, Boolean *out);
static OSStatus HB_GetPropertyDataSize(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *out);
static OSStatus HB_GetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 inSize, UInt32 *outSize, void *out);
static OSStatus HB_SetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 inSize, const void *in);
static OSStatus HB_StartIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client);
static OSStatus HB_StopIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client);
static OSStatus HB_GetZeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, Float64 *st, UInt64 *ht, UInt64 *seed);
static OSStatus HB_WillDoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op, Boolean *will, Boolean *inPlace);
static OSStatus HB_BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op, UInt32 frames, const AudioServerPlugInIOCycleInfo *info) { return kAudioHardwareNoError; }
static OSStatus HB_DoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, AudioObjectID stream, UInt32 client, UInt32 op, UInt32 frames, const AudioServerPlugInIOCycleInfo *info, void *mainBuf, void *secondaryBuf);
static OSStatus HB_EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op, UInt32 frames, const AudioServerPlugInIOCycleInfo *info) { return kAudioHardwareNoError; }

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    HB_QueryInterface, HB_AddRef, HB_Release,
    HB_Initialize, HB_CreateDevice, HB_DestroyDevice,
    HB_AddDeviceClient, HB_RemoveDeviceClient,
    HB_PerformConfigChange, HB_AbortConfigChange,
    HB_HasProperty, HB_IsPropertySettable, HB_GetPropertyDataSize, HB_GetPropertyData, HB_SetPropertyData,
    HB_StartIO, HB_StopIO, HB_GetZeroTimeStamp,
    HB_WillDoIOOperation, HB_BeginIOOperation, HB_DoIOOperation, HB_EndIOOperation,
};
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// Factory named in Info.plist (CFPlugInFactories).
void *HeadsetBarAudio_Create(CFAllocatorRef allocator, CFUUIDRef requestedTypeUUID) {
    if (!CFEqual(requestedTypeUUID, kAudioServerPlugInTypeUUID)) return NULL;
    return gDriverRef;
}

static HRESULT HB_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface) {
    if (inDriver != gDriverRef || !outInterface) return kAudioHardwareIllegalOperationError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gStateMutex);
        gRefCount++;
        pthread_mutex_unlock(&gStateMutex);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG HB_AddRef(void *inDriver) {
    pthread_mutex_lock(&gStateMutex);
    ULONG r = ++gRefCount;
    pthread_mutex_unlock(&gStateMutex);
    return r;
}

static ULONG HB_Release(void *inDriver) {
    pthread_mutex_lock(&gStateMutex);
    if (gRefCount > 0) gRefCount--;
    ULONG r = gRefCount;
    pthread_mutex_unlock(&gStateMutex);
    return r;
}

static OSStatus HB_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    gHost = inHost;
    gLog = os_log_create("local.headsetbar.driver", "driver");
    gQueue = dispatch_queue_create("local.headsetbar.driver", DISPATCH_QUEUE_SERIAL);
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    gHostTicksPerFrame = (1e9 * (Float64)tb.denom / (Float64)tb.numer) / kSampleRate;
    SetVolumeScalar(1.0f);
    dispatch_async(gQueue, ^{ EnsureConnection(); });
    return kAudioHardwareNoError;
}

static Boolean HB_HasProperty(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a) {
    UInt32 size = 0;
    return GetProperty(obj, a, 0, NULL, 0, &size, NULL) == kAudioHardwareNoError;
}

static OSStatus HB_IsPropertySettable(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, Boolean *out) {
    if (!HB_HasProperty(d, obj, pid, a)) return kAudioHardwareUnknownPropertyError;
    Boolean settable = false;
    switch (obj) {
    case kObjectID_Device: settable = a->mSelector == kAudioDevicePropertyNominalSampleRate; break;
    case kObjectID_Stream:
        settable = a->mSelector == kAudioStreamPropertyIsActive || a->mSelector == kAudioStreamPropertyVirtualFormat
                || a->mSelector == kAudioStreamPropertyPhysicalFormat;
        break;
    case kObjectID_Volume:
        settable = a->mSelector == kAudioLevelControlPropertyScalarValue || a->mSelector == kAudioLevelControlPropertyDecibelValue;
        break;
    case kObjectID_Mute: settable = a->mSelector == kAudioBooleanControlPropertyValue; break;
    }
    *out = settable;
    return kAudioHardwareNoError;
}

static OSStatus HB_GetPropertyDataSize(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *out) {
    return GetProperty(obj, a, qs, q, 0, out, NULL);
}

static OSStatus HB_GetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 inSize, UInt32 *outSize, void *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    return GetProperty(obj, a, qs, q, inSize, outSize, out);
}

static void Notify(AudioObjectID obj, AudioObjectPropertySelector s1, AudioObjectPropertySelector s2) {
    if (!gHost) return;
    AudioObjectPropertyAddress addrs[2] = {
        {s1, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
        {s2, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
    };
    gHost->PropertiesChanged(gHost, obj, s2 ? 2 : 1, addrs);
}

static OSStatus HB_SetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 inSize, const void *in) {
    switch (obj) {
    case kObjectID_Device:
        if (a->mSelector == kAudioDevicePropertyNominalSampleRate) {
            if (inSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
            return *(const Float64 *)in == kSampleRate ? kAudioHardwareNoError : kAudioHardwareIllegalOperationError;
        }
        break;
    case kObjectID_Stream:
        if (a->mSelector == kAudioStreamPropertyIsActive) {
            if (inSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            atomic_store(&gStreamActive, *(const UInt32 *)in != 0);
            Notify(obj, kAudioStreamPropertyIsActive, 0);
            return kAudioHardwareNoError;
        }
        if (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat) {
            if (inSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
            const AudioStreamBasicDescription *f = in;
            AudioStreamBasicDescription ours = StreamFormat();
            return (f->mSampleRate == ours.mSampleRate && f->mChannelsPerFrame == ours.mChannelsPerFrame
                    && f->mFormatID == ours.mFormatID && f->mBitsPerChannel == ours.mBitsPerChannel)
                ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
        }
        break;
    case kObjectID_Volume:
        if (inSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
        if (a->mSelector == kAudioLevelControlPropertyScalarValue) {
            SetVolumeScalar(*(const Float32 *)in);
        } else if (a->mSelector == kAudioLevelControlPropertyDecibelValue) {
            SetVolumeScalar(DBToScalar(*(const Float32 *)in));
        } else break;
        Notify(obj, kAudioLevelControlPropertyScalarValue, kAudioLevelControlPropertyDecibelValue);
        return kAudioHardwareNoError;
    case kObjectID_Mute:
        if (a->mSelector == kAudioBooleanControlPropertyValue) {
            if (inSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            atomic_store(&gMuted, *(const UInt32 *)in != 0);
            Notify(obj, kAudioBooleanControlPropertyValue, 0);
            return kAudioHardwareNoError;
        }
        break;
    default:
        return kAudioHardwareBadObjectError;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - Clients

static OSStatus HB_AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci) {
    if (!ci) return kAudioHardwareNoError;
    pthread_mutex_lock(&gStateMutex);
    if (gClientCount < kMaxClients) {
        gClients[gClientCount].client = ci->mClientID;
        gClients[gClientCount].pid = ci->mProcessID;
        gClientCount++;
    }
    UpdateHelperClient();
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus HB_RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci) {
    if (!ci) return kAudioHardwareNoError;
    pthread_mutex_lock(&gStateMutex);
    for (UInt32 i = 0; i < gClientCount; i++) {
        if (gClients[i].client == ci->mClientID) {
            gClients[i] = gClients[--gClientCount];
            break;
        }
    }
    UpdateHelperClient();
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

// MARK: - IO

static OSStatus HB_StartIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    if (dev != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIORunning++ == 0) {
        gNumberTimeStamps = 0;
        gAnchorHostTime = mach_absolute_time();
        struct HBRing *r = atomic_load(&gRing);
        if (r) atomic_fetch_add(&r->generation, 1);  // new timeline: helper resyncs
        gLastGain = atomic_load(&gMuted) ? 0.0f : atomic_load(&gVolumeGain);
        dispatch_async(gQueue, ^{ EnsureConnection(); SendIOState(1); });
    }
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus HB_StopIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    if (dev != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIORunning > 0 && --gIORunning == 0) {
        dispatch_async(gQueue, ^{ SendIOState(0); });
    }
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus HB_GetZeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
    // Called on the IO thread: the device's clock is the host clock at kSampleRate.
    const Float64 ticksPerPeriod = gHostTicksPerFrame * kZeroTSPeriod;
    const UInt64 now = mach_absolute_time();
    const UInt64 next = gAnchorHostTime + (UInt64)((gNumberTimeStamps + 1) * ticksPerPeriod);
    if (next <= now) gNumberTimeStamps++;
    *outSampleTime = gNumberTimeStamps * kZeroTSPeriod;
    *outHostTime = gAnchorHostTime + (UInt64)(gNumberTimeStamps * ticksPerPeriod);
    *outSeed = 1;
    return kAudioHardwareNoError;
}

static OSStatus HB_WillDoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op, Boolean *will, Boolean *inPlace) {
    // ProcessOutput: each client's audio before mixing (to drop the helper's own output).
    *will = op == kAudioServerPlugInIOOperationWriteMix || op == kAudioServerPlugInIOOperationProcessOutput;
    *inPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus HB_DoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, AudioObjectID stream, UInt32 client, UInt32 op, UInt32 frames, const AudioServerPlugInIOCycleInfo *info, void *mainBuf, void *secondaryBuf) {
    if (!mainBuf) return kAudioHardwareNoError;
    if (op == kAudioServerPlugInIOOperationProcessOutput) {
        if ((int64_t)client == atomic_load(&gHelperClient)) memset(mainBuf, 0, (size_t)frames * kChannels * sizeof(float));
        return kAudioHardwareNoError;
    }
    if (op != kAudioServerPlugInIOOperationWriteMix) return kAudioHardwareNoError;
    struct HBRing *r = atomic_load_explicit(&gRing, memory_order_acquire);
    if (!r || !atomic_load(&gStreamActive)) return kAudioHardwareNoError;
    // Volume and mute changes ramp over one IO cycle instead of jumping (no zipper noise).
    const float gain = atomic_load(&gMuted) ? 0.0f : atomic_load(&gVolumeGain);
    hb_ring_write(r, (int64_t)info->mOutputTime.mSampleTime, (const float *)mainBuf, frames, gLastGain, gain);
    gLastGain = gain;
    return kAudioHardwareNoError;
}
