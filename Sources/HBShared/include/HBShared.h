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
    int64_t readPos;
    uint32_t generation;
    int32_t primed;
} HBReader;

/// Allocates a zeroed, page-aligned ring that can be shared with xpc_shmem_create.
HBRing *_Nullable hb_ring_create(uint32_t capacityFrames, uint32_t sampleRate, size_t *_Nonnull outBytes);

/// Reads `frames` frames into separate left/right buffers, keeping roughly `targetLatency`
/// frames of buffer. Outputs silence when the writer is idle. Corrects slow clock drift
/// between the writer and the output device by skipping or repeating single frames.
void hb_ring_read(HBRing *_Nonnull ring, HBReader *_Nonnull reader, float *_Nonnull left, float *_Nonnull right,
                  uint32_t frames, uint32_t targetLatency);

/// Absolute write head (frames); changes while the driver is receiving audio.
int64_t hb_ring_write_head(const HBRing *_Nonnull ring);

/// Validates a mapped ring (e.g. from xpc_shmem_map); returns it, or NULL if it isn't one.
HBRing *_Nullable hb_ring_from_mapping(void *_Nullable addr, size_t bytes);

/// RMS level (0...1, louder channel) of the newest `frames` frames before the write head.
float hb_ring_level(const HBRing *_Nonnull ring, uint32_t frames);

#endif
