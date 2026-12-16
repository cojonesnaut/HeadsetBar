// Swift-facing API for the shared audio ring (reader side, used by the audio helper).
#ifndef HBShared_h
#define HBShared_h

#include <stddef.h>
#include <stdint.h>

/// Mach service vended by the audio helper (must match HB_SERVICE_NAME and the plists).
#define HB_SERVICE_NAME_STRING "local.headsetbar.audio"

typedef struct HBRing HBRing;

/// Per-reader state; zero-initialise before first use.
typedef struct {
    int64_t readPos;    // integer part of the read position (absolute frame)
    double frac;        // fractional part of the read position, 0 <= frac < 1
    double fill;        // smoothed buffer level (frames between read position and write head)
    double maxStep;     // largest recent write-head jump between two reads (slowly forgotten)
    int64_t lastWrite;  // write head seen by the previous read
    uint32_t generation;
    int32_t primed;
} HBReader;

/// Allocates a zeroed, page-aligned ring that can be shared with xpc_shmem_create.
HBRing *_Nullable hb_ring_create(uint32_t capacityFrames, uint32_t sampleRate, size_t *_Nonnull outBytes);

/// Reads `frames` frames into separate left/right buffers, keeping at least `targetLatency`
/// frames of buffer (more when the writer delivers in bigger blocks). Outputs silence when the
/// writer is idle. Corrects slow clock drift between the writer and the output device by
/// resampling very slightly (at most ±0.2 %), never by skipping or repeating frames.
void hb_ring_read(HBRing *_Nonnull ring, HBReader *_Nonnull reader, float *_Nonnull left, float *_Nonnull right,
                  uint32_t frames, uint32_t targetLatency);

/// Absolute write head (frames); changes while the driver is receiving audio.
int64_t hb_ring_write_head(const HBRing *_Nonnull ring);

/// Validates a mapped ring (e.g. from xpc_shmem_map); returns it, or NULL if it isn't one.
HBRing *_Nullable hb_ring_from_mapping(void *_Nullable addr, size_t bytes);

/// Loudness meter the helper publishes for the HeadsetBar app (Audio Reactive lighting), so the
/// app never needs the audio itself. Only the helper writes it.
typedef struct HBMeter HBMeter;

/// Allocates a zeroed, page-aligned meter that can be shared with xpc_shmem_create.
HBMeter *_Nullable hb_meter_create(size_t *_Nonnull outBytes);

/// Validates a mapped meter (e.g. from xpc_shmem_map); returns it, or NULL if it isn't one.
HBMeter *_Nullable hb_meter_from_mapping(void *_Nullable addr, size_t bytes);

/// Real-time safe: publishes the RMS level (louder channel) of one block of audio.
void hb_meter_update(HBMeter *_Nonnull meter, const float *_Nonnull left, const float *_Nonnull right, uint32_t frames);

/// Latest level (0...1); `outSequence` counts updates, so a reader can tell when the helper stopped playing.
float hb_meter_level(const HBMeter *_Nonnull meter, uint64_t *_Nonnull outSequence);

#endif
