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

#define HB_METER_MAGIC 0x48424D31u  // 'HBM1'

struct HBMeter {
    uint32_t magic;
    uint32_t reserved;
    _Atomic uint64_t sequence;
    _Atomic float level;
};

HBMeter *hb_meter_create(size_t *outBytes) {
    const size_t bytes = 16384;
    void *mem = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_SHARED, -1, 0);
    if (mem == MAP_FAILED) return NULL;
    memset(mem, 0, bytes);
    struct HBMeter *m = mem;
    m->magic = HB_METER_MAGIC;
    *outBytes = bytes;
    return m;
}

HBMeter *hb_meter_from_mapping(void *addr, size_t bytes) {
    const struct HBMeter *m = addr;
    return m && bytes >= sizeof(struct HBMeter) && m->magic == HB_METER_MAGIC ? (HBMeter *)addr : NULL;
}

void hb_meter_update(HBMeter *m, const float *left, const float *right, uint32_t frames) {
    double sl = 0, sr = 0;
    for (uint32_t i = 0; i < frames; i++) {
        sl += (double)left[i] * left[i];
        sr += (double)right[i] * right[i];
    }
    const double rms = frames ? sqrt((sl > sr ? sl : sr) / frames) : 0;
    atomic_store_explicit(&m->level, rms > 1 ? 1.0f : (float)rms, memory_order_relaxed);
    atomic_fetch_add_explicit(&m->sequence, 1, memory_order_release);
}

float hb_meter_level(const HBMeter *meter, uint64_t *outSequence) {
    struct HBMeter *m = (struct HBMeter *)meter;
    *outSequence = atomic_load_explicit(&m->sequence, memory_order_acquire);
    return atomic_load_explicit(&m->level, memory_order_relaxed);
}

static void silence(float *l, float *r, uint32_t from, uint32_t to) {
    for (uint32_t i = from; i < to; i++) { l[i] = 0; r[i] = 0; }
}

// 4-point cubic Hermite (Catmull-Rom) between x0 and x1; t = 0 returns x0 exactly.
static inline float hermite(float xm1, float x0, float x1, float x2, float t) {
    const float c1 = 0.5f * (x1 - xm1);
    const float c2 = xm1 - 2.5f * x0 + 2.0f * x1 - 0.5f * x2;
    const float c3 = 0.5f * (x2 - xm1) + 1.5f * (x0 - x1);
    return ((c3 * t + c2) * t + c1) * t + x0;
}

// How fast drift is corrected: an error of E frames changes the playback rate by E * kGain,
// i.e. it is worked off with a ~5 s time constant. Bounded to ±0.2 % (inaudible).
#define HB_DRIFT_TIME_CONSTANT 5.0
#define HB_MAX_RATE_OFFSET 0.002
// The buffer level is averaged over ~0.5 s: it jumps by a whole writer block at every write,
// and reacting to that jitter is exactly what must not happen.
#define HB_FILL_SMOOTHING_SECONDS 0.5

static void reset_reader(HBReader *s, int64_t w, uint32_t gen) {
    s->readPos = w;
    s->frac = 0;
    s->fill = 0;
    s->lastWrite = w;
    s->generation = gen;
    s->primed = 0;
}

void hb_ring_read(HBRing *ring, HBReader *s, float *left, float *right, uint32_t frames, uint32_t target) {
    struct HBRing *r = ring;
    const int64_t w = atomic_load_explicit(&r->writeHead, memory_order_acquire);
    const uint32_t gen = atomic_load_explicit(&r->generation, memory_order_acquire);
    const int64_t cap = r->capacity;
    const uint32_t mask = r->capacity - 1;
    const double rate = r->sampleRate ? r->sampleRate : 48000;

    // Writer restarted, or the writer's next block could overwrite what we're about to read: start over.
    if (gen != s->generation || s->readPos > w || w - s->readPos > cap - (int64_t)s->maxStep - 8) {
        reset_reader(s, w, gen);
        s->maxStep = 0;
    }

    // The writer delivers in blocks (its IO buffer). Remember the biggest recent jump so the
    // cushion always covers it; forget it slowly (half-life ~15 s at 512-frame reads).
    const int64_t step = w - s->lastWrite;
    s->lastWrite = w;
    s->maxStep *= 0.9995;
    if (step > 0 && step <= cap / 4 && step > s->maxStep) s->maxStep = (double)step;

    double want = s->maxStep + frames / 2.0 + 128;
    if (want < target) want = target;
    if (want > cap / 2) want = cap / 2;
    const int64_t wantFrames = (int64_t)want;

    int64_t avail = w - s->readPos;
    if (!s->primed) {
        // Wait until a full cushion has built up, then start exactly `want` frames behind.
        if (avail < wantFrames) { silence(left, right, 0, frames); return; }
        s->readPos = w - wantFrames;
        s->frac = 0;
        s->fill = (double)wantFrames;
        s->primed = 1;
    } else if (avail > wantFrames * 4 + (int64_t)frames) {
        // Way behind (e.g. after a stall): jump back to the target level.
        s->readPos = w - wantFrames;
        s->frac = 0;
        s->fill = (double)wantFrames;
    }

    // Smoothed level → playback rate (frames consumed per output frame).
    const double level = (double)(w - s->readPos) - s->frac;
    double a = frames / (HB_FILL_SMOOTHING_SECONDS * rate);
    if (a > 1) a = 1;
    s->fill += (level - s->fill) * a;
    double offset = (s->fill - want) / (HB_DRIFT_TIME_CONSTANT * rate);
    if (offset > HB_MAX_RATE_OFFSET) offset = HB_MAX_RATE_OFFSET;
    if (offset < -HB_MAX_RATE_OFFSET) offset = -HB_MAX_RATE_OFFSET;
    const double ratio = 1.0 + offset;

    // Interpolation reads up to two frames past the last position used.
    const int64_t lastNeeded = s->readPos + (int64_t)(s->frac + (frames - 1) * ratio) + 2;
    if (lastNeeded >= w) {
        // Ran dry (writer stopped or stalled): play what's left as is, then silence, and
        // rebuild a bigger cushion before playing again.
        avail = w - s->readPos;
        const uint32_t n = avail >= (int64_t)frames ? frames : (uint32_t)(avail > 0 ? avail : 0);
        for (uint32_t i = 0; i < n; i++) {
            const uint32_t idx = (uint32_t)((uint64_t)(s->readPos + i) & mask) * HB_RING_CHANNELS;
            left[i] = r->data[idx];
            right[i] = r->data[idx + 1];
        }
        silence(left, right, n, frames);
        s->readPos += n;
        s->frac = 0;
        s->primed = 0;
        s->maxStep += frames;
        if (s->maxStep > cap / 4) s->maxStep = cap / 4;
        return;
    }

    int64_t pos = s->readPos;
    double frac = s->frac;
    for (uint32_t i = 0; i < frames; i++) {
        const uint32_t im1 = (uint32_t)((uint64_t)(pos - 1) & mask) * HB_RING_CHANNELS;
        const uint32_t i0 = (uint32_t)((uint64_t)pos & mask) * HB_RING_CHANNELS;
        const uint32_t i1 = (uint32_t)((uint64_t)(pos + 1) & mask) * HB_RING_CHANNELS;
        const uint32_t i2 = (uint32_t)((uint64_t)(pos + 2) & mask) * HB_RING_CHANNELS;
        const float t = (float)frac;
        left[i] = hermite(r->data[im1], r->data[i0], r->data[i1], r->data[i2], t);
        right[i] = hermite(r->data[im1 + 1], r->data[i0 + 1], r->data[i1 + 1], r->data[i2 + 1], t);
        frac += ratio;
        const double whole = floor(frac);
        pos += (int64_t)whole;
        frac -= whole;
    }
    s->readPos = pos;
    s->frac = frac;
}
