#include "cq4_history.h"
#include "cq4.h"
#include <string.h>

enum { ID_AT=8 };
_Static_assert(sizeof(cq4_history)==CQ4_HISTORY_CAPACITY*CQ4_HISTORY_RECORD_SIZE+2*CQ4_HISTORY_ID_SIZE+2,
               "history blob layout");

static bool valid(const cq4_history *s) {
    return s && s->count<=CQ4_HISTORY_CAPACITY && s->lost<=1;
}

static void pop_oldest(cq4_history *s) {
    // ponytail: shift at most four records; use a ring only if capacity grows.
    --s->count;
    memmove(s->records,s->records+1,s->count*sizeof s->records[0]);
    memset(s->records[s->count],0,sizeof s->records[0]);
}

bool cq4_history_append(const cq4_history *current, cq4_history *next,
                        const cq4_history_event *e, cq4_history_signer sign) {
    if (!valid(current) || !next || next==current || !e || !sign || !e->eligible ||
        !e->generation || !e->boot || !e->version || e->missing==e->previous_missing ||
        !e->self || (e->self&(e->self-1)) || !(e->members&e->self)) return false;
    const uint16_t peers=e->members & (uint16_t)~e->self;
    if (!peers || ((e->missing|e->previous_missing)&(uint16_t)~peers)) return false;
    const uint32_t boot=cq4_le32(current->cursor);
    const uint32_t seq=e->boot==boot ? cq4_le32(current->cursor+4) : 0;
    if (e->boot<boot || seq==UINT32_MAX) return false;

    uint8_t record[CQ4_HISTORY_RECORD_SIZE]="CQR1";
    for (unsigned i=0;i<4;i++) record[7-i]=(uint8_t)(e->generation>>(8*i));
    cq4_put32(record+ID_AT,e->boot);
    cq4_put32(record+ID_AT+4,seq+1);
    cq4_put32(record+16,e->version);
    cq4_put32(record+20,e->uptime_ms);
    cq4_put16(record+24,e->members);
    cq4_put16(record+26,e->missing);
    if (!sign(record,CQ4_HISTORY_BODY_SIZE,record+CQ4_HISTORY_BODY_SIZE)) return false;

    *next=*current;
    if (next->count==CQ4_HISTORY_CAPACITY) {
        pop_oldest(next);
        next->lost=1;
    }
    memcpy(next->cursor,record+ID_AT,sizeof next->cursor);
    memcpy(next->records[next->count++],record,sizeof record);
    return true;
}

size_t cq4_history_read(const cq4_history *current, uint8_t out[CQ4_HISTORY_RECORD_SIZE]) {
    if (!valid(current) || !out) return 0;
    if (current->count) {
        memcpy(out,current->records[0],CQ4_HISTORY_RECORD_SIZE);
        return CQ4_HISTORY_RECORD_SIZE;
    }
    out[0]=current->lost ? CQ4_HISTORY_EMPTY_LOST : CQ4_HISTORY_EMPTY;
    return 1;
}

cq4_history_ack_result cq4_history_ack(const cq4_history *current, cq4_history *next,
                                      const uint8_t *id, size_t size) {
    if (!valid(current) || !next || next==current || !id || size!=CQ4_HISTORY_ID_SIZE ||
        !cq4_le32(id) || !cq4_le32(id+4)) return CQ4_HISTORY_ACK_REJECTED;
    if (!memcmp(current->last_ack,id,CQ4_HISTORY_ID_SIZE)) return CQ4_HISTORY_ACK_REPEAT;
    if (!current->count || memcmp(current->records[0]+ID_AT,id,CQ4_HISTORY_ID_SIZE))
        return CQ4_HISTORY_ACK_REJECTED;
    *next=*current;
    memcpy(next->last_ack,id,CQ4_HISTORY_ID_SIZE);
    pop_oldest(next);
    return CQ4_HISTORY_ACK_POP;
}

void cq4_history_drop_pending(cq4_history *next) {
    if (!next || !next->count) return;
    memset(next->records,0,sizeof next->records);
    next->count=0;
    next->lost=1;
}
