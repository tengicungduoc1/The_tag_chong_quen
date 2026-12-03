#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "confirm.h"

#define CQ_PAYLOAD_SIZE 101
#define CQ_SIGNATURE_SIZE 64
#define CQ_ENVELOPE_SIZE (CQ_PAYLOAD_SIZE+CQ_SIGNATURE_SIZE)
#define CQ_CLAIM_FRAME_SIZE 20

enum { CQ_OWNER_UNCLAIMED, CQ_OWNER_PENDING, CQ_OWNER_ACTIVE };
enum { CQ_CLAIM_READY, CQ_CLAIM_WAITING, CQ_CLAIM_EXPIRED, CQ_CLAIM_REJECTED };

typedef struct {
 uint8_t generation[4];
 uint8_t state;
 uint8_t ticket[CQ_ENVELOPE_SIZE], commit[CQ_ENVELOPE_SIZE];
} cq_owner_record;

typedef struct {
 cq_owner_record stored;
 uint8_t device[32];
 bool identity, trusted, healthy, challenge_seen, selected, work_pending, arm_pending;
 cq_confirm press;
 uint8_t input[CQ_ENVELOPE_SIZE], output[CQ_ENVELOPE_SIZE];
 uint8_t command, received, status, length, offset;
} cq_ownership;

bool cq_ownership_restore(cq_ownership *tag,const uint8_t device[32],const cq_owner_record *record,bool trusted);
void cq_ownership_close(cq_ownership *tag);
void cq_ownership_reject(cq_ownership *tag);
bool cq_ownership_write(cq_ownership *tag,const uint8_t *frame,size_t size);
void cq_ownership_work(cq_ownership *tag);
size_t cq_ownership_read(const cq_ownership *tag,uint8_t out[CQ_CLAIM_FRAME_SIZE]);
void cq_ownership_sample(cq_ownership *tag,uint32_t now,bool down);
bool cq_ownership_reset(cq_ownership *tag);
bool cq_ownership_led(const cq_ownership *tag);

// Target boundaries. All calls and all session state are serialized by the caller.
bool cq_ownership_verify(const uint8_t envelope[CQ_ENVELOPE_SIZE]);
bool cq_ownership_sign(uint8_t envelope[CQ_ENVELOPE_SIZE]);
bool cq_ownership_save(const cq_owner_record *record);
