#pragma once
#include "ownership.h"

#define CQ3_BODY_SIZE 88
#define CQ3_CAP_AT (CQ3_BODY_SIZE+CQ_SIGNATURE_SIZE)
#define CQ3_PROOF_SIZE (CQ3_CAP_AT+16)

typedef struct {
 cq_confirm press;
 uint8_t data[CQ3_PROOF_SIZE];
 uint8_t received,length,offset,status;
 bool hint_read,attempted,selected;
} cq_claim3;

void cq3_close(cq_claim3 *c);
bool cq3_write(cq_claim3 *c,const uint8_t *frame,size_t size,const uint8_t public_hint[69]);
size_t cq3_read(const cq_claim3 *c,uint8_t out[CQ_CLAIM_FRAME_SIZE]);
void cq3_sample(cq_claim3 *c,uint32_t now,bool down,const uint8_t device[32],const uint8_t generation[4],
                bool (*commit_proof)(uint8_t proof[CQ3_PROOF_SIZE]));
