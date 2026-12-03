#include "claim3.h"
#include "cq4.h"
#include "cq4_history.h"
#include "group.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static unsigned commits;
static bool commit(uint8_t proof[CQ3_PROOF_SIZE]) {
    assert(proof[40] == 1);
    ++commits;
    memset(proof + CQ3_BODY_SIZE, 0x52, CQ3_PROOF_SIZE - CQ3_BODY_SIZE);
    return true;
}

static void send_claim(cq_claim3 *c, uint8_t body[CQ3_BODY_SIZE]) {
    for (unsigned at = 0; at < CQ3_BODY_SIZE; at += 18) {
        uint8_t frame[20] = {1, at};
        size_t n = CQ3_BODY_SIZE - at;
        if (n > 18) n = 18;
        memcpy(frame + 2, body + at, n);
        assert(cq3_write(c, frame, n + 2, NULL));
    }
}

static void claim(void) {
    uint8_t digest[32] = {4}, gen[4] = {0, 0, 0, 1}, body[88] = "CQ3\x01";
    memcpy(body + 4, digest, 32);
    memcpy(body + 36, gen, 4);
    body[40] = body[56] = body[72] = 1;
    cq_claim3 c;
    cq3_close(&c);
    send_claim(&c, body);
    cq3_sample(&c, 100, true, digest, gen, commit);
    cq3_sample(&c, 135, false, digest, gen, commit);
    cq3_sample(&c, 166, false, digest, gen, commit);
    assert(commits == 0); /* A button held before the challenge must not confirm. */
    cq3_sample(&c, 200, true, digest, gen, commit);
    cq3_sample(&c, 231, true, digest, gen, commit);
    cq3_sample(&c, 260, false, digest, gen, commit);
    cq3_sample(&c, 291, false, digest, gen, commit);
    assert(commits == 1);
    uint8_t out[20];
    for (unsigned off = 0; off < 168; off += 17) {
        assert(cq3_write(&c, (uint8_t[]){8, off}, 2, NULL));
        size_t n = cq3_read(&c, out);
        assert(out[0] == 0 && out[1] == 168 && out[2] == off);
        assert(n == (off == 153 ? 18 : 20));
        if (off == 153) assert(out[17] == 0x52);
    }
    cq3_close(&c);
    send_claim(&c, body);
    cq3_sample(&c, 900, false, digest, gen, commit);
    cq3_sample(&c, 25900, false, digest, gen, commit);
    assert(c.status == CQ_CLAIM_EXPIRED && commits == 1);
    cq3_close(&c);
    memset(body+56,0,32);
    send_claim(&c, body);
    cq3_sample(&c, 26000, false, digest, gen, commit);
    assert(c.status == CQ_CLAIM_REJECTED && commits == 1);
}

static unsigned operations;
static size_t execute(uint8_t cmd, const uint8_t *input, uint8_t *out) {
    assert((cmd == CQ4_APPLY && input[16] == 1) || cmd == CQ4_STATUS || cmd == CQ4_RING ||
           cmd == 0x13 || (cmd == 0x14 && cq4_le32(input+16)==0x12345678 && cq4_le32(input+20)==256));
    ++operations;
    const size_t len = cmd == CQ4_APPLY ? CQ4_ACK_SIZE : cmd == 0x13 ? 1+CQ4_HISTORY_RECORD_SIZE :
        cmd == CQ4_STATUS ? 9 : 1;
    memset(out, cmd, len);
    return len;
}

static void ops(void) {
    uint8_t cap[16] = {0xa6}, cfg[24] = {1}, out[20];
    assert(cq4_config_decide((uint8_t[24]){0}, cfg) == 1);
    assert(cq4_config_decide(cfg, cfg) == 0);
    assert(cq4_config_decide(cfg, (uint8_t[24]){1, [23]=1}) == -1);
    assert(cq4_config_decide(cfg, (uint8_t[24]){2, [20]=3, [22]=2}) == -1);
    assert(cq4_config_decide(cfg, (uint8_t[24]){2, [20]=3, [22]=0}) == -1);
    assert(cq4_config_decide(cfg, (uint8_t[24]){2, [4]=1, [20]=3, [22]=0, [23]=2}) == 1);
    cq4_ops s;
    cq4_ops_close(&s);
    uint8_t first[20] = { CQ4_APPLY, 0 };
    memcpy(first + 2, cap, 16);
    memcpy(first + 18, cfg, 2);
    uint8_t middle[20] = { CQ4_APPLY, 18 }, last[6] = { CQ4_APPLY, 36 };
    memcpy(middle + 2, cfg + 2, 18);
    memcpy(last + 2, cfg + 20, 4);
    assert(cq4_ops_write(&s, first, sizeof first, 100, cap, NULL, execute));
    assert(cq4_ops_write(&s, middle, sizeof middle, 101, cap, NULL, execute));
    assert(operations == 0);
    assert(cq4_ops_write(&s, last, sizeof last, 105, cap, NULL, execute));
    assert(operations == 1);
    assert(cq4_ops_read(&s, out, 106) == 3 && out[0] == CQ_CLAIM_REJECTED);
    assert(cq4_ops_write(&s, (uint8_t[]){8, 51}, 2, 106, cap, NULL, execute));
    assert(cq4_ops_read(&s, out, 107) == 20 && out[0] == 0 && out[1] == 68 && out[2] == 51);
    assert(out[19] == CQ4_APPLY);
    assert(cq4_ops_write(&s, (uint8_t[]){8, 67}, 2, 108, cap, NULL, execute));
    assert(cq4_ops_read(&s, out, 109) == 4 && out[2] == 67 && out[3] == CQ4_APPLY);

    uint8_t status[18] = {CQ4_STATUS, 0};
    assert(cq4_ops_write(&s, status, sizeof status, 200, cap, NULL, execute));
    assert(cq4_ops_write(&s, (uint8_t[]){8, 0}, 2, 201, cap, NULL, execute));
    assert(cq4_ops_read(&s, out, 202) == 3 && out[0] == CQ_CLAIM_REJECTED && operations == 1);
    memcpy(status + 2, cap, 16);
    assert(cq4_ops_write(&s, status, sizeof status, 210, cap, NULL, execute));
    assert(cq4_ops_write(&s, (uint8_t[]){8, 0}, 2, 211, cap, NULL, execute));
    assert(cq4_ops_read(&s, out, 212) == 12 && out[0] == 0 && operations == 2);
    assert(cq4_ops_write(&s, first, sizeof first, 300, cap, NULL, execute));
    assert(cq4_ops_write(&s, middle, sizeof middle, 10301, cap, NULL, execute));
    assert(cq4_ops_write(&s, (uint8_t[]){8, 0}, 2, 10302, cap, NULL, execute));
    assert(cq4_ops_read(&s, out, 10303) == 3 && out[0] == CQ_CLAIM_EXPIRED && operations == 2);
}

static void scoped_ops(void) {
    const uint8_t cap[16] = {0xa6}, cap_copy[16] = {0xa6};
    /* HMAC-SHA256(cap, "cq4-nearby-v1") truncated to 16 bytes, no NUL. */
    const uint8_t nearby[16] = {0x86,0x68,0x1a,0xf7,0x46,0x67,0xb1,0x50,
                                0x78,0xf2,0x60,0x60,0x99,0xc6,0x21,0x83};
    const uint8_t zero[16] = {0};
    uint8_t frame[20] = {0}, out[20];
    cq4_ops s;
    cq4_ops_close(&s);

    for (uint8_t cmd = CQ4_STATUS; cmd <= CQ4_RING; ++cmd) {
        /* Both capabilities work for status and ring, including fragmented writes. */
        for (unsigned mode = 0; mode < 2; ++mode) {
            const uint8_t *token = mode ? nearby : cap;
            const unsigned before = operations;
            frame[0] = cmd; frame[1] = 0;
            memcpy(frame + 2, token, 8);
            assert(cq4_ops_write(&s, frame, 10, 1000, cap, nearby, execute));
            assert(operations == before);
            frame[1] = 8;
            memcpy(frame + 2, token + 8, 8);
            assert(cq4_ops_write(&s, frame, 10, 1001, cap, nearby, execute));
            assert(operations == before + 1);
            assert(cq4_ops_read(&s, out, 1002) == 3 && out[0] == CQ_CLAIM_REJECTED);
            assert(cq4_ops_write(&s, (uint8_t[]){8, 0}, 2, 1002, cap, nearby, execute));
            size_t len = cmd == CQ4_RING ? 1 : 9;
            assert(cq4_ops_read(&s, out, 1003) == len + 3 && out[0] == CQ_CLAIM_READY);
            assert(out[1] == len && out[2] == 0 && out[3] == cmd);
        }

        /* Wrong bytes, disabled nearby, or an all-zero token never authorize. */
        for (unsigned mode = 0; mode < 4; ++mode) {
            const unsigned before = operations;
            frame[0] = cmd; frame[1] = 0;
            memcpy(frame + 2, nearby, 16);
            if (mode < 2) frame[mode ? 17 : 2] ^= 1;
            if (mode == 3) memset(frame + 2, 0, 16);
            const uint8_t *allowed = mode < 2 ? nearby : mode == 2 ? NULL : zero;
            assert(cq4_ops_write(&s, frame, 18, 2000, cap, allowed, execute));
            assert(s.status == CQ_CLAIM_REJECTED && operations == before);
        }

        /* A matching nearby token is invalid without the nonzero full capability. */
        frame[0] = cmd; frame[1] = 0;
        memcpy(frame + 2, nearby, 16);
        const unsigned before = operations;
        assert(!cq4_ops_write(&s, frame, 18, 2100, NULL, nearby, execute));
        assert(!cq4_ops_write(&s, frame, 18, 2101, zero, nearby, execute));
        assert(s.status == CQ_CLAIM_REJECTED && operations == before);

        /* Identical scoped and full tokens are ambiguous; fail closed. */
        memcpy(frame + 2, cap, 16);
        assert(!cq4_ops_write(&s, frame, 18, 2200, cap, cap_copy, execute));
        assert(s.status == CQ_CLAIM_REJECTED && operations == before);
    }

    /* A disabled nearby credential must not disable legitimate full-cap access. */
    for (unsigned mode = 0; mode < 2; ++mode) {
        frame[0] = CQ4_STATUS; frame[1] = 0;
        memcpy(frame + 2, cap, 16);
        const unsigned before = operations;
        assert(cq4_ops_write(&s, frame, 18, 2500, cap, mode ? zero : NULL, execute));
        assert(s.status == CQ_CLAIM_READY && operations == before + 1);
    }

    /* The nearby credential can never authorize configuration writes. */
    uint8_t apply[40] = {0};
    apply[16] = 1;
    memcpy(apply, nearby, 16);
    const unsigned before = operations;
    for (unsigned off = 0; off < sizeof apply; off += 18) {
        size_t n = sizeof apply - off;
        if (n > 18) n = 18;
        frame[0] = CQ4_APPLY; frame[1] = off;
        memcpy(frame + 2, apply + off, n);
        assert(cq4_ops_write(&s, frame, n + 2, 3000 + off, cap, nearby, execute));
    }
    assert(s.status == CQ_CLAIM_REJECTED && operations == before);
    frame[0] = CQ4_APPLY; frame[1] = 0;
    memcpy(frame + 2, cap, 16);
    assert(!cq4_ops_write(&s, frame, 18, 3050, cap, cap_copy, execute));
    assert(s.status == CQ_CLAIM_REJECTED && operations == before);

    /* Full-capability APPLY still works when a distinct nearby token is enabled. */
    memcpy(apply, cap, 16);
    for (unsigned off = 0; off < sizeof apply; off += 18) {
        size_t n = sizeof apply - off;
        if (n > 18) n = 18;
        frame[0] = CQ4_APPLY; frame[1] = off;
        memcpy(frame + 2, apply + off, n);
        assert(cq4_ops_write(&s, frame, n + 2, 4000 + off, cap, nearby, execute));
    }
    assert(s.status == CQ_CLAIM_READY && operations == before + 1);

    /* Invalid response selection never exposes a previous result. */
    frame[0] = 8; frame[1] = 68;
    assert(!cq4_ops_write(&s, frame, 2, 4050, cap, nearby, execute));
    assert(!cq4_ops_write(&s, (uint8_t[]){8, 1}, 2, 4051, cap, nearby, execute));
    assert(cq4_ops_read(&s, out, 4052) == 3 && out[0] == CQ_CLAIM_REJECTED);

    /* Fragment order, size, and timeout checks also protect nearby operations. */
    frame[0] = CQ4_STATUS; frame[1] = 0;
    memcpy(frame + 2, nearby, 16);
    assert(!cq4_ops_write(&s, frame, sizeof frame, 4998, cap, nearby, execute));
    assert(!cq4_ops_write(&s, frame, sizeof frame + 1, 4999, cap, nearby, execute));
    frame[0] = 0x16;
    assert(!cq4_ops_write(&s, frame, 18, 5000, cap, nearby, execute));
    frame[0] = CQ4_STATUS;
    memcpy(frame + 2, nearby, 8);
    assert(!cq4_ops_write(&s, frame, 2, 5000, cap, nearby, execute));
    assert(cq4_ops_write(&s, frame, 10, 5001, cap, nearby, execute));
    frame[1] = 9;
    memcpy(frame + 2, nearby + 8, 8);
    assert(!cq4_ops_write(&s, frame, 10, 5002, cap, nearby, execute));
    frame[1] = 0;
    memcpy(frame + 2, nearby, 8);
    assert(cq4_ops_write(&s, frame, 10, 6000, cap, nearby, execute));
    frame[1] = 8;
    memcpy(frame + 2, nearby + 8, 8);
    assert(cq4_ops_write(&s, frame, 10, 16000, cap, nearby, execute));
    assert(s.status == CQ_CLAIM_EXPIRED && operations == before + 1);
}

static void history_ops(void) {
    const uint8_t cap[16]={1}, nearby[16]={2};
    uint8_t read[18]={0x13,0}, ack[24]={0}, frame[20], out[20];
    cq4_ops s;
    cq4_ops_close(&s);
    memcpy(read+2,nearby,16);
    assert(cq4_ops_write(&s,read,sizeof read,100,cap,nearby,execute));
    for (unsigned offset=0; offset<93; offset+=17) {
        assert(cq4_ops_write(&s,(uint8_t[]){8,offset},2,101,cap,nearby,execute));
        const size_t n=cq4_ops_read(&s,out,102);
        assert(n==(offset==85 ? 11u : 20u) && out[0]==CQ_CLAIM_READY && out[1]==93 && out[2]==offset);
        for (size_t i=3;i<n;++i) assert(out[i]==0x13);
    }
    cq4_put32(ack+16,0x12345678);
    cq4_put32(ack+20,256);
    for (int allowed=0;allowed<2;++allowed) {
        memcpy(ack,allowed ? nearby : (uint8_t[16]){3},16);
        frame[0]=0x14; frame[1]=0;
        memcpy(frame+2,ack,18);
        assert(cq4_ops_write(&s,frame,20,110,cap,nearby,execute));
        frame[1]=18; memcpy(frame+2,ack+18,6);
        assert(cq4_ops_write(&s,frame,8,111,cap,nearby,execute));
        assert(cq4_ops_write(&s,(uint8_t[]){8,0},2,112,cap,nearby,execute));
        assert(cq4_ops_read(&s,out,113)==(allowed ? 4u : 3u));
        assert(out[0]==(allowed ? CQ_CLAIM_READY : CQ_CLAIM_REJECTED));
    }
}

static size_t monitor_calls;
static size_t monitor_execute(uint8_t cmd,const uint8_t *in,uint8_t *out) {
    assert(cmd==0x15 && in[16]==7 && in[20]==0xd1);
    memset(out,0,68);
    out[0]=7;
    ++monitor_calls;
    return 68;
}
static void monitor_ops(void) {
    cq4_ops s;
    const uint8_t cap[16]={0x12}, nearby[16]={0x34};
    uint8_t data[36]={0}, frame[20]={0x15,0}, out[20];
    data[16]=7; data[20]=0xd1;
    for (unsigned m=0;m<2;m++) {
        cq4_ops_close(&s);
        memcpy(data,m?cap:nearby,16);
        frame[1]=0; memcpy(frame+2,data,18);
        assert(cq4_ops_write(&s,frame,sizeof frame,1,cap,nearby,monitor_execute));
        assert(!monitor_calls);
        frame[1]=18; memcpy(frame+2,data+18,18);
        assert(cq4_ops_write(&s,frame,sizeof frame,2,cap,nearby,monitor_execute));
        assert(monitor_calls==m);
        assert(s.status==(m ? CQ_CLAIM_READY : CQ_CLAIM_REJECTED));
        assert(cq4_ops_write(&s,(uint8_t[]){8,0},2,3,cap,nearby,monitor_execute));
        assert(cq4_ops_read(&s,out,4)==(m ? 20u : 3u));
        if (m) assert(out[1]==68 && out[3]==7);
    }
}

static void radio(void) {
    uint8_t frame[24]={0};
    cq4_peer last={0}, p={.boot=2,.seq=19,.episode=15,.missing=4,.slot=1,.flags=CQ4_RADIO_MUTED};
    cq4_radio_pack(frame,&p);
    assert(frame[0]==0xa4 && frame[1]==0x21 && frame[2]==2 && frame[6]==19 && frame[10]==15 && frame[14]==4);
    assert(cq4_radio_accept(&last,frame,7,0));
    assert(!cq4_radio_accept(&last,frame,7,0));
    assert(cq4_radio_mute(&last,12,cq4_stamp(2,14)));
    assert(!cq4_radio_mute(&last,12,cq4_stamp(2,15)));
    assert(!cq4_radio_mute(&last,8,0));
    p.boot=1; p.seq=99; cq4_radio_pack(frame,&p);
    assert(!cq4_radio_accept(&last,frame,7,0));
    p.boot=3; p.seq=1; p.episode=0; p.flags=0; p.missing=0; cq4_radio_pack(frame,&p);
    assert(cq4_radio_accept(&last,frame,7,0));
    assert(!cq4_radio_mute(&last,4,0));
    p.seq=2; p.missing=2; p.episode=2; cq4_radio_pack(frame,&p);
    assert(!cq4_radio_accept(&last,frame,7,0));
}

int main(void) {
    claim();
    ops();
    scoped_ops();
    history_ops();
    monitor_ops();
    radio();
    puts("CQ4 core: claim, full/scoped ops, monitor ACK, framing, version, radio order and episode mute passed");
}
