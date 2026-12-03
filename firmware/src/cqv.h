#ifndef CQV_H
#define CQV_H

#include <stdbool.h>
#include <stdint.h>

enum { CQV_MAX_SCHEDULES = 8, CQV_REPORT_SIZE = 40, CQV_IMU_GAP_MS = 1000 };

typedef struct { uint8_t days_mask; uint16_t minute; } cqv_schedule;
typedef struct {
    uint32_t revision;
    uint8_t state;                 /* 0 standalone, 1 pending, 2 paired */
    uint8_t key[16];
    uint8_t interval;              /* minutes, 1..59 */
    uint8_t schedule_count;
    cqv_schedule schedules[CQV_MAX_SCHEDULES];
} cqv_config;
typedef struct {
    cqv_config config;
    uint32_t now, ttl, id;         /* server Unix seconds, remaining seconds, command ID */
    char action;                   /* N, S, C */
} cqv_control;

/* A known absence/presence is supplied only after stable authenticated BLE windows. */
typedef enum {
    CQV_MONITOR_PENDING, CQV_MONITOR_STANDALONE,
    CQV_MONITOR_ABSENT, CQV_MONITOR_PRESENT
} cqv_monitor;
enum {
    CQV_STATUS = 0, CQV_ABNORMAL_START = 1, CQV_ABNORMAL_FIX = 2,
    CQV_ABNORMAL_END = 3, CQV_LOCATE_START = 4, CQV_LOCATE_FIX = 5,
    CQV_LOCATE_END = 6, CQV_SCHEDULE = 7, CQV_SCHEDULE_MISSED = 8
};
enum {
    CQV_HAS_FIX = 1, CQV_IMU_VALID = 2, CQV_MOVING = 4,
    CQV_MONITOR_SEEN = 8, CQV_MONITOR_KNOWN = 16,
    CQV_ABNORMAL_ACTIVE = 32, CQV_LOCATE_ACTIVE = 64, CQV_GNSS_UNSUPPORTED = 128
};

/* Return false without enqueueing if the bounded event queue is full. On success,
   set *seq to the actual report sequence. For ABNORMAL_START, ref is 0 on entry:
   the callback MUST write that report's own seq into its ref. For LOCATE_END,
   ref is the cancel ID when canceled, otherwise the active start ID. Location
   events request a fresh fix; never synthesize one. Callback must not re-enter. */
typedef bool (*cqv_emit_fn)(void *context, uint8_t event, uint32_t ref, uint32_t *seq);
typedef struct {
    uint64_t ms;                   /* monotonic milliseconds */
    uint32_t utc;                  /* Unix seconds, only when utc_valid */
    bool utc_valid, online, imu_valid, moving; /* online means GNSS work can run now */
    cqv_monitor monitor;
} cqv_sample;
typedef struct {
    cqv_config config;
    cqv_emit_fn emit;
    void *context;
    uint64_t last_ms, last_sample_ms, motion_since, still_since, abnormal_due, locate_due, locate_until;
    uint32_t abnormal_ref, locate_id, last_command_id, schedule_cursor;
    bool configured, sampled, motion_timing, still_timing, abnormal, locate, schedule_clock, time_seen;
    bool abnormal_ending, locate_ending; /* expired/ended but event queue was full */
} cqv_state;

typedef struct {
    uint32_t generation, boot, seq, revision;
    uint8_t event, flags;
    uint16_t battery_mv;
    int32_t lat_e7, lng_e7;
    uint32_t fix_utc, ref;
} cqv_report;

/* Strict single ASCII line, no whitespace; output unchanged on failure. */
bool cqv_parse_control(const char *line, cqv_control *out);
void cqv_init(cqv_state *s, cqv_emit_fn emit, void *context);
/* utc_now must include transit; derive it from authenticated server time plus
   monotonic elapsed time, never trust the unauthenticated local wall clock.
   Expired/old commands are ignored independently of newer config. On false,
   config or end event may already be applied: retry or roll back atomically.
   Persist config, command high-water mark and outbox atomically before delivery;
   preserve schedule_cursor across reboot if missed schedules must survive reboot. */
bool cqv_apply_control(cqv_state *s, const cqv_control *control, uint64_t ms, uint32_t utc_now);
/* Call at least once per CQV_IMU_GAP_MS while sensor samples remain valid.
   A sample gap, invalid sample or backward monotonic clock resets IMU timers. */
void cqv_step(cqv_state *s, const cqv_sample *sample);
/* Returns monitor/IMU/session flags; add fix and unsupported bits as measured. */
uint8_t cqv_flags(const cqv_state *s, const cqv_sample *sample);
/* Server requires nonzero generation/boot/seq, nonzero ref on events, battery
   0 or 2500..4500 mV and fix UTC >= 2024-01-01. Caller validates fix freshness
   and future time. Output unchanged on invalid input. */
bool cqv_pack_report(uint8_t out[CQV_REPORT_SIZE], const cqv_report *report);

#endif
