#include "cqv.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

typedef struct { uint8_t event; uint32_t ref, seq; } record;
typedef struct { record r[256]; unsigned n; bool reject; } logbook;
static bool emit(void *ctx, uint8_t event, uint32_t ref, uint32_t *seq) {
    logbook *l=ctx;
    if (l->reject || l->n == 256) return false;
    *seq = l->n + 1;
    l->r[l->n++] = (record){event, event==CQV_ABNORMAL_START ? *seq : ref, *seq};
    return true;
}
static const char *base="CQV1|1700000000|7|0|00000000000000000000000000000000|5|-|N|0|0";
static cqv_control control(const char *line) {
    cqv_control c;
    assert(cqv_parse_control(line,&c));
    return c;
}
static void parser(void) {
    cqv_control c=control(base), untouched;
    assert(c.now==1700000000u && c.config.revision==7 && c.config.state==0 && c.config.interval==5);
    c=control("CQV1|4294967295|4294967295|2|00112233445566778899aabbccddeeff|59|1:0,2:1439,3:5,4:10,8:12,16:9,32:42,64:42|S|4294967295|900");
    assert(c.config.schedule_count==8 && c.config.schedules[1].minute==1439 && c.id==UINT32_MAX && c.config.key[15]==255);
    const char *bad[]={
        "", "CQV1|1700000000|7|0|00000000000000000000000000000000|5|-|N|0|0\n",
        "CQV1|4294967296|7|0|00000000000000000000000000000000|5|-|N|0|0",
        "CQV1|1|7|3|00000000000000000000000000000000|5|-|N|0|0",
        "CQV1|1|7|2|00000000000000000000000000000000|5|-|N|0|0",
        "CQV1|1|7|1|10000000000000000000000000000000|5|-|N|0|0",
        "CQV1|1|7|2|A0112233445566778899aabbccddeeff|5|-|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|0|-|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|60|-|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|0:1|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|128:1|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|1:1440|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|1:1,|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|1:1,1:2,1:3,1:4,1:5,1:6,1:7,1:8,1:9|N|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|X|0|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|N|1|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|S|0|1",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|S|1|0",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|C|1|901",
        "CQV1|1|7|0|00000000000000000000000000000000|5|-|N|0|0|junk"
    };
    for (unsigned i=0;i<sizeof bad/sizeof *bad;i++) {
        memset(&c,0x5a,sizeof c); untouched=c;
        assert(!cqv_parse_control(bad[i],&c));
        assert(!memcmp(&c,&untouched,sizeof c));
    }
    assert(!cqv_parse_control(NULL,&c) && !cqv_parse_control(base,NULL));
}
static void pack(void) {
    cqv_report r={0}; uint8_t b[40];
    r.generation=0x12345678; r.boot=0x11223344; r.seq=0xaabbccdd; r.revision=0x10203040;
    r.event=CQV_LOCATE_FIX; r.flags=CQV_HAS_FIX|CQV_IMU_VALID; r.battery_mv=3749;
    r.lat_e7=-123456789; r.lng_e7=987654321; r.fix_utc=1704067200u; r.ref=0x76543210;
    const uint8_t expected[]={
        0x43,0x51,0x54,0x31,0x12,0x34,0x56,0x78,0x44,0x33,0x22,0x11,
        0xdd,0xcc,0xbb,0xaa,0x40,0x30,0x20,0x10,5,3,0xa5,0x0e,
        0xeb,0x32,0xa4,0xf8,0xb1,0x68,0xde,0x3a,0x80,0x00,0x92,0x65,0x10,0x32,0x54,0x76};
    assert(cqv_pack_report(b,&r) && !memcmp(b,expected,40));
    r.flags=0; r.event=0; assert(cqv_pack_report(b,&r));
    for (unsigned i=24;i<40;i++) assert(b[i]==0);
    r.flags=CQV_HAS_FIX; r.lat_e7=900000001; assert(!cqv_pack_report(b,&r));
    r.lat_e7=0; r.lng_e7=1800000001; assert(!cqv_pack_report(b,&r));
    r.lng_e7=0; r.fix_utc=0; assert(!cqv_pack_report(b,&r));
    r.flags=0; r.event=9; assert(!cqv_pack_report(b,&r));
    r.event=CQV_LOCATE_START; r.ref=0; assert(!cqv_pack_report(b,&r));
    r.ref=1; r.generation=0; assert(!cqv_pack_report(b,&r));
    r.generation=1; r.boot=0; assert(!cqv_pack_report(b,&r));
    r.boot=1; r.seq=0; assert(!cqv_pack_report(b,&r));
    r.seq=1; r.battery_mv=2499; assert(!cqv_pack_report(b,&r));
    r.battery_mv=4501; assert(!cqv_pack_report(b,&r));
    assert(!cqv_pack_report(NULL,&r) && !cqv_pack_report(b,NULL));
}
static void sample(cqv_state *s,uint64_t ms,bool valid,bool moving,cqv_monitor monitor) {
    cqv_sample v={ms,0,false,false,valid,moving,monitor}; cqv_step(s,&v);
}
static void contiguous(cqv_state *s,uint64_t begin,uint64_t end,bool moving,cqv_monitor monitor) {
    for (uint64_t t=begin;t<=end;t+=1000) sample(s,t,true,moving,monitor);
}
static void motion(void) {
    cqv_state s; logbook l={0}; cqv_init(&s,emit,&l);
    cqv_control c=control(base); assert(cqv_apply_control(&s,&c,0,c.now));
    contiguous(&s,0,2000,true,CQV_MONITOR_STANDALONE); assert(!s.abnormal && l.n==0);
    sample(&s,3000,false,false,CQV_MONITOR_STANDALONE);
    contiguous(&s,4000,6000,true,CQV_MONITOR_STANDALONE); assert(!s.abnormal);
    sample(&s,7000,true,true,CQV_MONITOR_STANDALONE);
    assert(s.abnormal && l.n==1 && l.r[0].event==CQV_ABNORMAL_START && s.abnormal_ref==1 && l.r[0].ref==1);
    contiguous(&s,8000,306000,true,CQV_MONITOR_STANDALONE); assert(l.n==1);
    sample(&s,307000,true,true,CQV_MONITOR_STANDALONE); assert(l.n==2 && l.r[1].event==CQV_ABNORMAL_FIX && l.r[1].ref==1);
    contiguous(&s,308000,607000,false,CQV_MONITOR_STANDALONE);
    sample(&s,608000,false,false,CQV_MONITOR_STANDALONE);
    contiguous(&s,609000,1208000,false,CQV_MONITOR_STANDALONE); assert(s.abnormal);
    sample(&s,1209000,true,false,CQV_MONITOR_STANDALONE); assert(!s.abnormal && l.r[l.n-1].event==CQV_ABNORMAL_END);

    memset(&l,0,sizeof l); cqv_init(&s,emit,&l);
    c=control("CQV1|1700000000|8|1|00000000000000000000000000000000|5|-|N|0|0");
    assert(cqv_apply_control(&s,&c,0,c.now));
    contiguous(&s,0,5000,true,CQV_MONITOR_ABSENT); assert(!s.abnormal && !l.n);
    c=control("CQV1|1700000000|9|2|00112233445566778899aabbccddeeff|5|-|N|0|0");
    assert(cqv_apply_control(&s,&c,5000,c.now));
    sample(&s,6000,true,true,CQV_MONITOR_PENDING); assert(!s.abnormal);
    sample(&s,7000,true,true,CQV_MONITOR_ABSENT); assert(s.abnormal);
    cqv_sample v={8000,0,false,false,true,true,CQV_MONITOR_PRESENT};
    assert((cqv_flags(&s,&v)&(CQV_MONITOR_SEEN|CQV_MONITOR_KNOWN|CQV_ABNORMAL_ACTIVE))==(CQV_MONITOR_SEEN|CQV_MONITOR_KNOWN|CQV_ABNORMAL_ACTIVE));
    cqv_step(&s,&v); assert(!s.abnormal && l.r[l.n-1].event==CQV_ABNORMAL_END);

    memset(&l,0,sizeof l); cqv_init(&s,emit,&l); c=control(base);
    assert(cqv_apply_control(&s,&c,0,c.now));
    sample(&s,0,true,true,CQV_MONITOR_STANDALONE); sample(&s,3000,true,true,CQV_MONITOR_STANDALONE);
    assert(!s.abnormal); contiguous(&s,4000,6000,true,CQV_MONITOR_STANDALONE); assert(s.abnormal);

    /* Alternating fresh moving/still samples cannot cover an old 3-second span. */
    memset(&l,0,sizeof l); cqv_init(&s,emit,&l); c=control(base);
    assert(cqv_apply_control(&s,&c,0,c.now));
    for (uint64_t t=0;t<=3000;t+=1000) {
        sample(&s,t,true,true,CQV_MONITOR_STANDALONE);
        sample(&s,t,true,false,CQV_MONITOR_STANDALONE);
    }
    assert(!s.abnormal && l.n==0);
}
static void commands(void) {
    cqv_state s; logbook l={0}; cqv_init(&s,emit,&l);
    cqv_control c=control("CQV1|1700000000|7|0|00000000000000000000000000000000|5|-|S|11|30");
    assert(cqv_apply_control(&s,&c,10000,1700000005));
    assert(s.locate && s.locate_id==11 && l.n==1 && l.r[0].event==CQV_LOCATE_START);
    assert(cqv_apply_control(&s,&c,11000,1700000006) && l.n==1);
    sample(&s,70000,false,false,CQV_MONITOR_STANDALONE); assert(l.n==2 && l.r[1].event==CQV_LOCATE_FIX && l.r[1].ref==11);
    c.action='S'; c.id=12; assert(cqv_apply_control(&s,&c,71000,1700000007));
    assert(l.r[2].event==CQV_LOCATE_END && l.r[2].ref==11 && l.r[3].event==CQV_LOCATE_START && s.locate_id==12);
    c.action='C'; c.id=13; assert(cqv_apply_control(&s,&c,72000,1700000008));
    assert(!s.locate && l.r[4].event==CQV_LOCATE_END && l.r[4].ref==13);
    c.action='S'; c.id=12; assert(cqv_apply_control(&s,&c,73000,1700000009) && !s.locate);
    c.id=14; assert(cqv_apply_control(&s,&c,74000,1700000030) && !s.locate);
    c.id=13; assert(cqv_apply_control(&s,&c,75000,1700000010) && !s.locate);
    c.id=15; c.now=1700000030; assert(cqv_apply_control(&s,&c,80000,c.now));
    sample(&s,979999,false,false,CQV_MONITOR_STANDALONE); assert(s.locate);
    sample(&s,980000,false,false,CQV_MONITOR_STANDALONE); assert(!s.locate && l.r[l.n-1].event==CQV_LOCATE_END);
    c.id=16; l.reject=true; unsigned n=l.n;
    assert(!cqv_apply_control(&s,&c,1000000,c.now) && !s.locate && s.last_command_id==15 && l.n==n);
    l.reject=false; assert(cqv_apply_control(&s,&c,1000000,c.now) && s.locate);
    c.config.revision=6; assert(!cqv_apply_control(&s,&c,1001000,c.now));
    c.config.revision=7; c.id=17; l.reject=true;
    assert(!cqv_apply_control(&s,&c,1001000,c.now) && s.locate && s.locate_id==16);
    l.reject=false; assert(cqv_apply_control(&s,&c,1001000,c.now) && s.locate_id==17);
    /* Every valid cancellation must ACK its own ID, even without a session. */
    memset(&l,0,sizeof l); cqv_init(&s,emit,&l); c=control(base);
    c.action='C'; c.id=20; c.ttl=30;
    assert(cqv_apply_control(&s,&c,0,c.now));
    assert(!s.locate && l.n==1 && l.r[0].event==CQV_LOCATE_END && l.r[0].ref==20);
    assert(cqv_apply_control(&s,&c,1000,c.now+1) && l.n==1);
    c.action='S'; c.id=21;
    assert(!cqv_apply_control(&s,&c,999,c.now+1) && !s.locate);
    sample(&s,999,false,false,CQV_MONITOR_STANDALONE); assert(!s.locate);
    assert(cqv_apply_control(&s,&c,1000,c.now+1) && s.locate);
}
static void backpressure(void) {
    cqv_state s; logbook l={0}; cqv_init(&s,emit,&l);
    cqv_control c=control(base); assert(cqv_apply_control(&s,&c,0,c.now));
    l.reject=true; contiguous(&s,0,3000,true,CQV_MONITOR_STANDALONE);
    assert(!s.abnormal && l.n==0);
    l.reject=false; sample(&s,4000,true,true,CQV_MONITOR_STANDALONE);
    assert(s.abnormal && l.n==1 && s.abnormal_ref==1);
    c=control("CQV1|1700000000|8|2|00112233445566778899aabbccddeeff|5|-|N|0|0");
    assert(cqv_apply_control(&s,&c,4000,c.now));
    l.reject=true; sample(&s,5000,true,true,CQV_MONITOR_PRESENT);
    assert(!s.abnormal && l.n==1); /* Present ends session even if queue is full. */
    l.reject=false; sample(&s,6000,true,true,CQV_MONITOR_PENDING);
    assert(!s.abnormal && l.n==2 && l.r[1].event==CQV_ABNORMAL_END && l.r[1].ref==1);
    memset(&l,0,sizeof l); cqv_init(&s,emit,&l); c=control(base);
    c.action='S'; c.id=10; c.ttl=900; assert(cqv_apply_control(&s,&c,0,c.now));
    l.reject=true; sample(&s,900000,false,false,CQV_MONITOR_STANDALONE);
    assert(!s.locate && l.n==1);
    l.reject=false; sample(&s,901000,false,false,CQV_MONITOR_STANDALONE);
    assert(l.n==2 && l.r[1].event==CQV_LOCATE_END && l.r[1].ref==10);
}
static void simultaneous(void) {
    cqv_state s; logbook l={0}; cqv_init(&s,emit,&l);
    cqv_control c=control(base); assert(cqv_apply_control(&s,&c,0,c.now));
    contiguous(&s,0,3000,true,CQV_MONITOR_STANDALONE); assert(s.abnormal);
    c.action='S'; c.id=1; c.ttl=900; assert(cqv_apply_control(&s,&c,3000,c.now));
    assert(s.abnormal && s.locate);
    c.action='C'; c.id=2; assert(cqv_apply_control(&s,&c,4000,c.now));
    assert(s.abnormal && !s.locate && l.r[l.n-1].ref==2);
}
static void schedule(void) {
    cqv_state s; logbook l={0}; cqv_init(&s,emit,&l);
    /* 2024-01-01 Monday 00:00 Vietnam = 2023-12-31 17:00 UTC. */
    cqv_control c=control("CQV1|1704041999|1|0|00000000000000000000000000000000|5|1:0,1:1|N|0|0");
    assert(cqv_apply_control(&s,&c,0,c.now));
    cqv_sample v={1000,1704042000u,true,true,false,false,CQV_MONITOR_STANDALONE};
    cqv_step(&s,&v); assert(l.n==1 && l.r[0].event==CQV_SCHEDULE && l.r[0].ref==1704042000u);
    v.ms=61000; v.utc=1704042060u; v.online=false; cqv_step(&s,&v); assert(l.n==1);
    v.ms=122000; v.utc=1704042121u; v.online=true; cqv_step(&s,&v);
    assert(l.n==2 && l.r[1].event==CQV_SCHEDULE_MISSED && l.r[1].ref==1704042060u);
    cqv_step(&s,&v); assert(l.n==2);
    v.utc=1704042000u; cqv_step(&s,&v); v.utc=1704042121u; cqv_step(&s,&v); assert(l.n==2);
    v.utc=1704646800u; v.ms+=1000; cqv_step(&s,&v);
    assert(l.n==3 && l.r[2].event==CQV_SCHEDULE && l.r[2].ref==1704646800u);

    /* Boot-time restore without server clock must not replay decades of entries. */
    memset(&l,0,sizeof l); cqv_init(&s,emit,&l);
    c.action='N'; c.id=c.ttl=c.now=0;
    assert(cqv_apply_control(&s,&c,0,0));
    v=(cqv_sample){1000,1704042000u,true,true,false,false,CQV_MONITOR_STANDALONE};
    cqv_step(&s,&v);
    assert(l.n==1 && l.r[0].event==CQV_SCHEDULE && l.r[0].ref==1704042000u);
    /* Full queue retains cursor; retry reports each unique missed/due slot. */
    memset(&l,0,sizeof l); cqv_init(&s,emit,&l);
    c.now=1704041999u; c.config.schedule_count=3;
    c.config.schedules[2]=c.config.schedules[0];
    assert(cqv_apply_control(&s,&c,0,c.now));
    l.reject=true; cqv_step(&s,&v); assert(l.n==0);
    l.reject=false; v.ms=61000; v.utc=1704042060u; cqv_step(&s,&v);
    assert(l.n==2 && l.r[0].event==CQV_SCHEDULE_MISSED && l.r[0].ref==1704042000u);
    assert(l.r[1].event==CQV_SCHEDULE && l.r[1].ref==1704042060u);
}
int main(void) {
    parser(); pack(); motion(); commands(); backpressure(); simultaneous(); schedule();
    puts("CQV parser, wire, IMU continuity, monitor, commands and weekly schedule: OK");
    return 0;
}
