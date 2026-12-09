// Shared-memory audio ring between the HeadsetBar audio driver (writer, inside coreaudiod)
// and the HeadsetBar audio helper (reader). C only: the driver includes this directly.
#ifndef HBRingLayout_h
#define HBRingLayout_h

#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#define HB_RING_MAGIC 0x48425231u  // 'HBR1'
#define HB_RING_CHANNELS 2u
#define HB_SERVICE_NAME "local.headsetbar.audio"

struct HBRing {
    uint32_t magic;
    uint32_t channels;            // always HB_RING_CHANNELS
    uint32_t capacity;            // frames, power of two
    uint32_t sampleRate;
    _Atomic int64_t writeHead;    // absolute frame index just past the newest written frame
    _Atomic uint32_t generation;  // bumped by the writer whenever its timeline restarts
    uint32_t reserved;
    float data[];                 // capacity * channels, interleaved
};

static inline size_t hb_ring_bytes(uint32_t capacity) {
    return sizeof(struct HBRing) + (size_t)capacity * HB_RING_CHANNELS * sizeof(float);
}

static inline int hb_ring_valid(const struct HBRing *r, size_t mappedBytes) {
    return r && mappedBytes >= sizeof(struct HBRing) && r->magic == HB_RING_MAGIC
        && r->channels == HB_RING_CHANNELS && r->capacity >= 1024 && (r->capacity & (r->capacity - 1)) == 0
        && mappedBytes >= hb_ring_bytes(r->capacity);
}

/// Writer side (real-time safe): copy `frames` interleaved stereo frames to absolute position
/// `sampleTime`, scaled by a gain that moves linearly from `gainFrom` to `gainTo` across the
/// block, then publish the new write head.
static inline void hb_ring_write(struct HBRing *r, int64_t sampleTime, const float *src, uint32_t frames,
                                 float gainFrom, float gainTo) {
    const uint32_t mask = r->capacity - 1;
    const float step = frames ? (gainTo - gainFrom) / (float)frames : 0;
    for (uint32_t i = 0; i < frames; i++) {
        const float gain = gainFrom == gainTo ? gainTo : gainFrom + step * (float)(i + 1);
        const uint32_t idx = (uint32_t)((uint64_t)(sampleTime + i) & mask) * HB_RING_CHANNELS;
        r->data[idx] = src[i * 2] * gain;
        r->data[idx + 1] = src[i * 2 + 1] * gain;
    }
    atomic_store_explicit(&r->writeHead, sampleTime + frames, memory_order_release);
}

#endif
