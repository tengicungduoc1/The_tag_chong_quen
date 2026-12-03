#include "cq4_history.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static const cq4_history_event event = {
    .generation=0x01020304, .boot=0x89abcdef, .version=0x10203040, .uptime_ms=0x55667788,
    .self=0x0010, .members=0x8431, .missing=0x8400, .eligible=true,
};
static uint8_t signed_body[28];

static bool sign_fixture(const uint8_t *body, size_t len, uint8_t *sig) {
    assert(len==sizeof signed_body);
    memcpy(signed_body,body,len);
    for (unsigned i=0;i<64;i++) sig[i]=(uint8_t)(0xa0+i);
    return true;
}

static bool sign_failure(const uint8_t *body, size_t len, uint8_t *sig) {
    sign_fixture(body,len,sig);
    return false;
}

static void wire_and_restart(void) {
    const uint8_t golden[28]={
        'C','Q','R','1', 1,2,3,4, 0xef,0xcd,0xab,0x89, 4,3,2,1,
        0x40,0x30,0x20,0x10, 0x88,0x77,0x66,0x55, 0x31,0x84, 0,0x84,
    };
    cq4_history current={.cursor={0xef,0xcd,0xab,0x89,3,3,2,1}}, next={0};
    uint8_t out[92], blob[sizeof next];
    assert(cq4_history_read(&current,out)==1 && out[0]==0);
    assert(cq4_history_append(&current,&next,&event,sign_fixture));
    assert(cq4_history_read(&current,out)==1 && out[0]==0);
    memcpy(blob,&next,sizeof blob);
    memset(&next,0,sizeof next);
    memcpy(&current,blob,sizeof current);
    assert(cq4_history_read(&current,out)==92 && !memcmp(out,golden,sizeof golden));
    assert(!memcmp(signed_body,golden,sizeof golden));
    for (unsigned i=0;i<64;i++) assert(out[28+i]==0xa0+i);

    const uint8_t wrong_boot[]={0xee,0xcd,0xab,0x89,4,3,2,1};
    const uint8_t wrong_seq[]={0xef,0xcd,0xab,0x89,5,3,2,1};
    const uint8_t *id=golden+8;
    assert(cq4_history_ack(&current,&next,id,7)==CQ4_HISTORY_ACK_REJECTED);
    assert(cq4_history_ack(&current,&next,id,9)==CQ4_HISTORY_ACK_REJECTED);
    assert(cq4_history_ack(&current,&next,wrong_boot,8)==CQ4_HISTORY_ACK_REJECTED);
    assert(cq4_history_ack(&current,&next,wrong_seq,8)==CQ4_HISTORY_ACK_REJECTED);
    assert(cq4_history_read(&current,out)==92 && !memcmp(out,golden,sizeof golden));
    assert(cq4_history_ack(&current,&next,id,8)==CQ4_HISTORY_ACK_POP);
    assert(cq4_history_read(&current,out)==92); /* Failed commit must not remove the head. */
    memcpy(blob,&next,sizeof blob);
    memcpy(&current,blob,sizeof current);
    next.count=0x5a;
    assert(cq4_history_ack(&current,&next,id,8)==CQ4_HISTORY_ACK_REPEAT && next.count==0x5a);
    assert(cq4_history_read(&current,out)==1 && out[0]==0);

    cq4_history_event seen=event;
    seen.previous_missing=event.missing;
    seen.missing=0;
    assert(cq4_history_append(&current,&next,&seen,sign_fixture));
    current=next;
    assert(cq4_history_read(&current,out)==92 && !memcmp(out+8,wrong_seq,8));
    assert(out[26]==0 && out[27]==0);
    ++seen.boot;
    seen.previous_missing=0;
    seen.missing=2;
    seen.version=0x12345678;
    seen.members=0x0012;
    assert(cq4_history_append(&current,&next,&seen,sign_fixture));
    current=next;
    assert(cq4_history_read(&current,out)==92 && out[16]==0x40 && out[24]==0x31);
    assert(cq4_history_ack(&current,&next,wrong_seq,8)==CQ4_HISTORY_ACK_POP);
    current=next;
    const uint8_t new_id[]={0xf0,0xcd,0xab,0x89,1,0,0,0};
    assert(cq4_history_read(&current,out)==92 && !memcmp(out+8,new_id,8));
    assert(out[16]==0x78 && out[24]==0x12);
    assert(cq4_history_ack(&current,&next,id,8)==CQ4_HISTORY_ACK_REJECTED);
    assert(!cq4_history_append(&current,&next,&event,sign_fixture)); /* Stale boot. */
}

static void overflow(void) {
    cq4_history current={0},next;
    cq4_history_event transition=event;
    uint8_t id[8]={0xef,0xcd,0xab,0x89,1},out[92];
    for (unsigned i=1;i<=6;i++) {
        transition.previous_missing=i%2 ? 0 : event.missing;
        transition.missing=i%2 ? event.missing : 0;
        assert(cq4_history_append(&current,&next,&transition,sign_fixture));
        current=next;
        assert(current.lost==(i==6));
    }
    assert(cq4_history_ack(&current,&next,id,8)==CQ4_HISTORY_ACK_REJECTED);
    for (id[4]=2;id[4]<=6;id[4]++) {
        assert(cq4_history_read(&current,out)==92 && !memcmp(out+8,id,8));
        assert(cq4_history_ack(&current,&next,id,8)==CQ4_HISTORY_ACK_POP);
        current=next;
    }
    assert(cq4_history_read(&current,out)==1 && out[0]==1);
}

static void reject_ineligible(void) {
    cq4_history current={0},next={.count=0x5a};
    cq4_history_event invalid=event;
    invalid.eligible=false;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.previous_missing=invalid.missing;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.missing=2;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.missing=invalid.self;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.previous_missing=invalid.self;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.self=0x30;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    invalid=event; invalid.members=invalid.self;
    assert(!cq4_history_append(&current,&next,&invalid,sign_fixture));
    assert(!cq4_history_append(&current,&next,&event,sign_failure) && next.count==0x5a);
    const cq4_history exhausted={.cursor={0xef,0xcd,0xab,0x89,0xff,0xff,0xff,0xff}};
    assert(!cq4_history_append(&exhausted,&next,&event,sign_fixture));
}

static void discard_old_mapping(void) {
    cq4_history current={0}, next;
    uint8_t out[92];
    cq4_history_drop_pending(&current);
    assert(cq4_history_read(&current,out)==1 && out[0]==0);
    assert(cq4_history_append(&current,&next,&event,sign_fixture));
    cq4_history_drop_pending(&next);
    assert(cq4_history_read(&next,out)==1 && out[0]==1);
    current=next;
    cq4_history_event changed=event;
    ++changed.version;
    changed.members=0x0012;
    changed.missing=2;
    assert(cq4_history_append(&current,&next,&changed,sign_fixture));
    assert(cq4_history_read(&next,out)==92 && out[12]==2 && out[24]==0x12);
}

int main(void) {
    wire_and_restart();
    overflow();
    reject_ineligible();
    discard_old_mapping();
    puts("CQ4 history checks passed");
    return 0;
}
