#include "cq4.h"
#include "cqv_wifi_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static unsigned wifi_calls, lte_calls, wifi_status, lte_status;
static const char *wifi_body, *lte_body;
static const char *const control="CQV1|1796120283|2|0|00000000000000000000000000000000|5|-|N|0|0";
static bool wifi(const char *json,char *out,unsigned *status) {
    ++wifi_calls; assert(!strcmp(json,"same signed request"));
    *status=wifi_status;
    if (wifi_body) strcpy(out,wifi_body);
    return wifi_status!=0;
}
static bool lte(const char *json,char *out,unsigned *status) {
    ++lte_calls; assert(!strcmp(json,"same signed request"));
    *status=lte_status;
    if (lte_body) strcpy(out,lte_body);
    return lte_status!=0;
}
static size_t executed(uint8_t cmd,const uint8_t *input,uint8_t *out) {
    assert((cmd==CQV_WIFI_BEGIN && *input==1) || (cmd==CQV_WIFI_SET && *input==0xaa));
    const size_t size=cmd==CQV_WIFI_BEGIN?28:16;
    memset(out,0x5a,size); return size;
}

int main(void) {
    cqv_ap a[5]={{{0x10,0,0,0,0,1},-67},{{0x10,0,0,0,0,1},-66},
        {{0x12,0,0,0,0,2},-35},{{0x20,0,0,0,0,3},-81},{{0,0,0,0,0,0},-40}};
    uint8_t report[CQV_WIFI_SCAN_MAX]={0};
    assert(cqv_pack_scan(report,3,7,9,a,5)==30);
    assert(!memcmp(report,"CQW1\0\0\0\3\7\0\0\0\11\0\0\0",16));
    assert(report[16]==0x10 && report[22]==(uint8_t)-67 && report[23]==0x20 && report[29]==(uint8_t)-81);
    assert(!cqv_pack_scan(report,3,7,9,a,3));
    assert(!cqv_pack_scan(report,0,7,9,a,5));
    cqv_fix fix;
    uint16_t radius=0;
    assert(cqv_wifi_parse("CQW1|7|9|161000000|1081234567|54|1796120283",7,9,&fix,&radius));
    assert(fix.lat_e7==161000000 && fix.lng_e7==1081234567 && fix.utc==1796120283 && radius==54);
    assert(!cqv_wifi_parse("CQW1|7|10|161000000|1081234567|54|1796120283",7,9,&fix,&radius));
    assert(!cqv_wifi_parse("CQW1|7|9|161000000|1081234567|151|1796120283",7,9,&fix,&radius));
    assert(!cqv_wifi_parse("CQW1|7|9|161000000|1800000001|54|1796120283",7,9,&fix,&radius));
    assert(!cqv_wifi_parse("CQW1|7|9|161000000|1081234567|0|1796120283",7,9,&fix,&radius));
    assert(!cqv_wifi_parse("CQW1|7|9|+161000000|1081234567|54|1796120283",7,9,&fix,&radius));
    assert(!cqv_wifi_parse("CQW1|7|9|161000000|1081234567|54|1796120283\n",7,9,&fix,&radius));
    cqv_report point={.generation=3,.boot=7,.seq=9,.revision=4,.event=CQV_LOCATE_FIX,.flags=CQV_HAS_FIX,
        .lat_e7=161000000,.lng_e7=1081234567,.fix_utc=1796120283,.ref=8};
    assert(cqv_pack_located(report,&point,54)==42 && !memcmp(report,"CQT2",4) && report[40]==54 && report[41]==0);
    assert(!cqv_pack_located(report,&point,151));
    point.event=CQV_LOCATE_START;
    assert(!cqv_pack_located(report,&point,54));
    assert(cqv_pack_located(report,&point,0)==40 && !memcmp(report,"CQT1",4));

    char reply[CQV_MODEM_REPLY_MAX]; unsigned status;
    wifi_body=control; wifi_status=200; lte_status=200; lte_body=control;
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,0,0) && status==200 && !lte_calls);
    wifi_body="<html>portal</html>";
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,0,0) && !strcmp(reply,control) && lte_calls==1);
    wifi_status=0;
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,0,0) && lte_calls==2);
    wifi_status=409;
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,0,0) && status==409 && lte_calls==2);
    wifi_status=200; wifi_body="CQW1|7|9|161000000|1081234567|54|1796120283";
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,7,9) && lte_calls==2);
    wifi_status=204; wifi_body=NULL;
    assert(cqv_post_auto("same signed request",reply,&status,wifi,lte,7,9) && status==204 && lte_calls==2);
    wifi_status=503; lte_status=0;
    assert(!cqv_post_auto("same signed request",reply,&status,wifi,lte,0,0) && lte_calls==3);

    cq4_ops ops; cq4_ops_close(&ops);
    uint8_t cap[16]={1}, limited[16]={2}, read[20], frame[20]={0};
    assert(cq4_ops_write(&ops,(uint8_t[14]){CQV_WIFI_BEGIN,0,1},14,1,cap,limited,executed));
    assert(cq4_ops_write(&ops,(uint8_t[]){8,0},2,2,cap,limited,executed));
    assert(cq4_ops_read(&ops,read,2)==20 && read[1]==28);
    assert(!cq4_ops_write(&ops,(uint8_t[14]){CQV_WIFI_BEGIN,0,1},14,3,NULL,limited,executed));
    for (size_t off=0;off<CQV_WIFI_SET_SIZE;) {
        size_t n=CQV_WIFI_SET_SIZE-off; if (n>18) n=18;
        frame[0]=CQV_WIFI_SET; frame[1]=(uint8_t)off; memset(frame+2,0xaa,n);
        assert(cq4_ops_write(&ops,frame,n+2,20+(uint32_t)off,cap,limited,executed));
        off+=n;
    }
    assert(cq4_ops_write(&ops,(uint8_t[]){8,0},2,200,cap,limited,executed));
    assert(cq4_ops_read(&ops,read,200)==19 && read[1]==16);
    assert(!cq4_nonzero(ops.data,sizeof ops.data));
    puts("Wi-Fi scan, point source, HTTPS fallback and BLE framing PASS");
}
