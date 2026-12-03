#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CQ4_HISTORY_CAPACITY 5
#define CQ4_HISTORY_BODY_SIZE 28
#define CQ4_HISTORY_SIGNATURE_SIZE 64
#define CQ4_HISTORY_RECORD_SIZE (CQ4_HISTORY_BODY_SIZE + CQ4_HISTORY_SIGNATURE_SIZE)
#define CQ4_HISTORY_ID_SIZE 8

enum { CQ4_HISTORY_EMPTY=0, CQ4_HISTORY_EMPTY_LOST=1 };
typedef enum {
    CQ4_HISTORY_ACK_REJECTED=-1, CQ4_HISTORY_ACK_REPEAT=0, CQ4_HISTORY_ACK_POP=1,
} cq4_history_ack_result;

// Zero-init. Persist these bytes with the owning epoch and the caller's storage version.
// On owner change clear records/ACK/loss; preserve cursor if boot is unchanged.
typedef struct {
    uint8_t cursor[CQ4_HISTORY_ID_SIZE], last_ack[CQ4_HISTORY_ID_SIZE]; // boot LE || seq LE
    uint8_t count, lost; // Loss sticks across ACKs and reboots within this ownership epoch.
    uint8_t records[CQ4_HISTORY_CAPACITY][CQ4_HISTORY_RECORD_SIZE];
} cq4_history;

typedef struct {
    uint32_t generation, boot, version, uptime_ms;
    uint16_t self, members, previous_missing, missing;
    bool eligible; // Active group, already armed before this verified scan window.
} cq4_history_event;

// Sign exactly the given CQR1 body with device P-256/SHA-256; output raw r || s.
typedef bool (*cq4_history_signer)(const uint8_t *body, size_t size, uint8_t *signature);

// Updates only a distinct `next`, on append success or ACK_POP. Commit before publishing it.
bool cq4_history_append(const cq4_history *current, cq4_history *next,
                        const cq4_history_event *event, cq4_history_signer sign);
// After capability authorization: 92 bytes oldest signed report, 1 byte empty marker, 0 invalid.
size_t cq4_history_read(const cq4_history *current, uint8_t out[CQ4_HISTORY_RECORD_SIZE]);
// After phone durable store: exact 8-byte boot LE || seq LE. The last successful ACK can repeat.
cq4_history_ack_result cq4_history_ack(const cq4_history *current, cq4_history *next,
                                      const uint8_t *id, size_t size);
// If the original config mapping cannot be resolved, drop on a commit candidate, never relabel.
void cq4_history_drop_pending(cq4_history *next);
