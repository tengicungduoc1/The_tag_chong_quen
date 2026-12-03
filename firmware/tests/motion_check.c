#include <assert.h>
#include <stdint.h>
#include "../src/motion.h"

static void no_fresh_data_cannot_extend_sensor_health(void) {
    cq_motion m = {0};
    uint8_t burst[7] = {0x87, 0x80, 0x3e}; // Overrun/axis flags without ZYXDA.
    assert(cq_lis3dh_poll(&m, 10, 0, burst) == CQ_LIS3DH_WAIT);
    assert(!m.valid);
    assert(cq_lis3dh_poll(&m, 300, 0, burst) == CQ_LIS3DH_WAIT); // High-resolution startup may take 280 ms.
    assert(cq_lis3dh_poll(&m, 401, 0, burst) == CQ_LIS3DH_FAULT);
    burst[0] = 0x88; // ZYXDA and overrun: the latest complete sample is available.
    assert(cq_lis3dh_poll(&m, 520, 480, burst) == CQ_LIS3DH_SAMPLE);
    assert(m.valid && m.xyz[0] == 1000 && m.last_sample == 520);
    burst[0] = 0;
    burst[2] = 0xc1; // Undefined/stale data must neither move the tag nor reset the clock.
    assert(cq_lis3dh_poll(&m, 720, 480, burst) == CQ_LIS3DH_WAIT);
    assert(m.xyz[0] == 1000 && m.last_sample == 520 && !m.moving);
    assert(cq_lis3dh_poll(&m, 721, 480, burst) == CQ_LIS3DH_FAULT && !m.valid);
    burst[0] = 0x08;
    assert(cq_lis3dh_poll(&m, 820, 780, burst) == CQ_LIS3DH_SAMPLE);
    assert(m.xyz[0] < 0 && !m.moving);
    assert(cq_lis3dh_poll(&m, 860, 780, NULL) == CQ_LIS3DH_FAULT && !m.valid);
    assert(cq_lis3dh_poll(&m, 0, UINT32_MAX - 20u, burst) == CQ_LIS3DH_SAMPLE);
    burst[0] = 0;
    assert(cq_lis3dh_poll(&m, 201, UINT32_MAX - 20u, burst) == CQ_LIS3DH_FAULT);
}

int main(void) {
    no_fresh_data_cannot_extend_sensor_health();
    // LIS3DHTR, 12-bit high resolution, ±2g: 1 mg/LSB left justified.
    assert(cq_lis3dh_mg(0x80, 0x3e) == 1000);
    assert(cq_lis3dh_mg(0x80, 0xc1) == -1000);
    assert(cq_lis3dh_mg(0xf0, 0xff) == -1);
    assert(cq_lis3dh_mg(0, 0x80) == -2048);
    cq_motion motion = {0};
    const uint8_t xyz[6] = {0x80, 0x3e, 0x80, 0xc1, 0xf0, 0xff};
    assert(!cq_motion_read(&motion, 0, xyz));
    assert(motion.valid && motion.xyz[0] == 1000 && motion.xyz[1] == -1000 && motion.xyz[2] == -1);
    assert(!cq_motion_read(&motion, 40, NULL) && !motion.valid);
    motion = (cq_motion){0};
    // Static +/-1g cannot arm motion, including the first sample after an error.
    assert(!cq_motion_sample(&motion, 0, 0, 0, 1000, true));
    assert(!cq_motion_sample(&motion, 40, 0, 0, 1003, true));
    assert(!cq_motion_sample(&motion, 80, 0, 0, 830, true));
    assert(cq_motion_sample(&motion, 120, 0, 0, 1180, true));
    assert(cq_motion_sample(&motion, 160, 0, 0, 1000, true));
    for (uint32_t t = 200; t <= 1700; t += 40)
        cq_motion_sample(&motion, t, 0, 0, 1000, true);
    assert(!cq_motion_sample(&motion, 1740, 0, 0, 1000, true));
    assert(!cq_motion_sample(&motion, 1780, 0, 0, 810, true));
    assert(cq_motion_sample(&motion, 1820, 0, 0, 1190, true));
    assert(!cq_motion_sample(&motion, 1860, 0, 0, 0, false));
    assert(!cq_motion_sample(&motion, 1900, -1000, 0, 0, true));
    assert(!cq_motion_sample(&motion, 1940, -1000, 0, 0, true));
    // A sampling gap must not turn stale history into new motion.
    assert(!cq_motion_sample(&motion, 1980, -750, 0, 0, true));
    assert(!cq_motion_sample(&motion, 3000, -1250, 0, 0, true));
    motion = (cq_motion){0};
    assert(!cq_motion_sample(&motion, UINT32_MAX - 79u, 0, 0, 1000, true));
    assert(!cq_motion_sample(&motion, UINT32_MAX - 39u, 0, 0, 750, true));
    assert(cq_motion_sample(&motion, 0, 0, 0, 1250, true));
    assert(cq_motion_sample(&motion, 40, 0, 0, 1000, true));
}
