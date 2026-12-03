#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t last_sample, last_motion;
    int16_t xyz[3];
    unsigned consecutive;
    bool valid, moving;
} cq_motion;

enum { CQ_MOTION_DELTA_MG = 120, CQ_MOTION_GAP_MS = 200, CQ_MOTION_HOLD_MS = 1500 };

static inline int16_t cq_lis3dh_mg(uint8_t lo, uint8_t hi) {
    int value = ((unsigned)hi << 4) | (lo >> 4);
    return (int16_t)(value >= 2048 ? value - 4096 : value);
}

// ponytail: sample-to-sample acceleration with two votes; tune against measured
// motion on the final board, then add LIS3DH wake interrupts to save power.
static inline bool cq_motion_sample(cq_motion *m, uint32_t now,
                                    int16_t x, int16_t y, int16_t z, bool valid) {
    if (!valid) {
        *m = (cq_motion){0};
        return false;
    }
    if (m->valid && now - m->last_sample > CQ_MOTION_GAP_MS)
        *m = (cq_motion){0};
    const int16_t sample[3] = {x, y, z};
    bool changed = false;
    for (unsigned i = 0; i < 3; ++i) {
        int32_t delta = (int32_t)sample[i] - m->xyz[i];
        changed |= delta >= CQ_MOTION_DELTA_MG || delta <= -CQ_MOTION_DELTA_MG;
        m->xyz[i] = sample[i];
    }
    if (m->moving && now - m->last_motion >= CQ_MOTION_HOLD_MS)
        m->moving = false;
    if (m->valid && changed) {
        if (m->consecutive < 2) ++m->consecutive;
        if (m->consecutive == 2) {
            m->moving = true;
            m->last_motion = now;
        }
    } else {
        m->consecutive = 0;
    }
    m->valid = true;
    m->last_sample = now;
    return m->moving;
}

static inline bool cq_motion_read(cq_motion *m, uint32_t now, const uint8_t xyz[6]) {
    if (!xyz) return cq_motion_sample(m, now, 0, 0, 0, false);
    return cq_motion_sample(m, now, cq_lis3dh_mg(xyz[0], xyz[1]),
                            cq_lis3dh_mg(xyz[2], xyz[3]), cq_lis3dh_mg(xyz[4], xyz[5]), true);
}

enum { CQ_LIS3DH_XYZ_READY = 0x08, CQ_LIS3DH_START_MS = 400 }; // 25 Hz high-resolution startup: 7/ODR.
typedef enum { CQ_LIS3DH_WAIT, CQ_LIS3DH_SAMPLE, CQ_LIS3DH_FAULT } cq_lis3dh_result;

// Status (0x27) and six XYZ bytes. NULL denotes a failed I2C transaction.
static inline cq_lis3dh_result cq_lis3dh_poll(cq_motion *m, uint32_t now, uint32_t started,
                                            const uint8_t sample[7]) {
    if (sample && (sample[0] & CQ_LIS3DH_XYZ_READY)) {
        cq_motion_read(m, now, sample+1);
        return CQ_LIS3DH_SAMPLE;
    }
    if (sample && (m->valid ? now-m->last_sample <= CQ_MOTION_GAP_MS
                           : now-started <= CQ_LIS3DH_START_MS)) return CQ_LIS3DH_WAIT;
    cq_motion_read(m, now, NULL);
    return CQ_LIS3DH_FAULT;
}
