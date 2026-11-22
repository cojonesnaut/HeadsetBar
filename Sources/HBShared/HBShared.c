#include "HBShared.h"
#include "HBRingLayout.h"

#include <math.h>
#include <sys/mman.h>

HBRing *hb_ring_create(uint32_t capacityFrames, uint32_t sampleRate, size_t *outBytes) {
    const size_t page = 16384;
    size_t bytes = (hb_ring_bytes(capacityFrames) + page - 1) / page * page;
    void *mem = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_SHARED, -1, 0);
    if (mem == MAP_FAILED) return NULL;
    memset(mem, 0, bytes);
    struct HBRing *r = mem;
    r->magic = HB_RING_MAGIC;
    r->channels = HB_RING_CHANNELS;
    r->capacity = capacityFrames;
    r->sampleRate = sampleRate;
    atomic_store(&r->writeHead, 0);
    atomic_store(&r->generation, 0);
    *outBytes = bytes;
    return r;
}

int64_t hb_ring_write_head(const HBRing *ring) {
    return atomic_load_explicit(&((struct HBRing *)ring)->writeHead, memory_order_acquire);
}

HBRing *hb_ring_from_mapping(void *addr, size_t bytes) {
    return hb_ring_valid((const struct HBRing *)addr, bytes) ? (HBRing *)addr : NULL;
}

float hb_ring_level(const HBRing *ring, uint32_t frames) {
    const struct HBRing *r = ring;
    const int64_t w = atomic_load_explicit(&((struct HBRing *)r)->writeHead, memory_order_acquire);
    if (frames > r->capacity / 2) frames = r->capacity / 2;
    if (w < (int64_t)frames) return 0;
    const uint32_t mask = r->capacity - 1;
    double sl = 0, sr = 0;
    for (int64_t p = w - frames; p < w; p++) {
        const uint32_t idx = (uint32_t)((uint64_t)p & mask) * HB_RING_CHANNELS;
        const float a = r->data[idx], b = r->data[idx + 1];
        sl += (double)a * a;
        sr += (double)b * b;
    }
    const double rms = sqrt((sl > sr ? sl : sr) / frames);
    return rms > 1 ? 1.0f : (float)rms;
}

static void silence(float *l, float *r, uint32_t from, uint32_t to) {
    for (uint32_t i = from; i < to; i++) { l[i] = 0; r[i] = 0; }
}

void hb_ring_read(HBRing *ring, HBReader *s, float *left, float *right, uint32_t frames, uint32_t target) {
    struct HBRing *r = ring;
    const int64_t w = atomic_load_explicit(&r->writeHead, memory_order_acquire);
    const uint32_t gen = atomic_load_explicit(&r->generation, memory_order_acquire);
    const int64_t cap = r->capacity;

    // Writer restarted, or we fell impossibly far behind / ahead: start over at the write head.
    if (gen != s->generation || s->readPos > w || w - s->readPos > cap - (int64_t)frames - target) {
        s->readPos = w;
        s->generation = gen;
        s->primed = 0;
    }

    int64_t avail = w - s->readPos;
    if (!s->primed) {
        // Wait until a full latency cushion has built up, so we never replay stale audio.
        if (avail < (int64_t)target) { silence(left, right, 0, frames); return; }
        s->primed = 1;
    }

    // Clock drift: keep the cushion near `target`.
    if (avail > (int64_t)target * 3) {
        s->readPos = w - target;  // way behind (e.g. after a stall): jump
    } else if (avail > (int64_t)target + 256) {
        s->readPos += 1;          // slightly behind: skip one frame
    } else if (avail < (int64_t)target - 256 && avail > (int64_t)frames) {
        s->readPos -= 1;          // slightly ahead: repeat one frame
    }
    avail = w - s->readPos;

    const uint32_t n = avail >= (int64_t)frames ? frames : (uint32_t)(avail > 0 ? avail : 0);
    const uint32_t mask = r->capacity - 1;
    for (uint32_t i = 0; i < n; i++) {
        const uint32_t idx = (uint32_t)((uint64_t)(s->readPos + i) & mask) * HB_RING_CHANNELS;
        left[i] = r->data[idx];
        right[i] = r->data[idx + 1];
    }
    silence(left, right, n, frames);
    s->readPos += n;
    if (n < frames) s->primed = 0;  // ran dry: rebuild the cushion before playing again
}
