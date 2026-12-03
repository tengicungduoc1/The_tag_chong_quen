#include "cqv_wifi_core.h"
#include "cq4.h"
#include <limits.h>
#include <string.h>

size_t cqv_pack_scan(uint8_t *out,uint32_t generation,uint32_t boot,uint32_t seq,const cqv_ap *aps,size_t count) {
    if (!generation || generation>INT32_MAX || !boot || !seq) return 0;
    memcpy(out,"CQW1",4);
    for (unsigned i=0;i<4;i++) out[4+i]=(uint8_t)(generation>>(24-8*i));
    cq4_put32(out+8,boot);
    cq4_put32(out+12,seq);
    size_t used=0;
    for (size_t i=0;i<count && used<CQV_WIFI_AP_LIMIT;i++) {
        const cqv_ap *a=&aps[i];
        if ((a->bssid[0]&3) || !cq4_nonzero(a->bssid,6) || a->rssi < -127 || a->rssi > -10) continue;
        bool repeat=false;
        for (size_t j=0;j<used;j++) if (!memcmp(a->bssid,out+16+7*j,6)) repeat=true;
        if (repeat) continue;
        memcpy(out+16+7*used,a->bssid,6);
        out[22+7*used++]=(uint8_t)a->rssi;
    }
    return used>=2 ? 16+7*used : 0;
}

size_t cqv_pack_located(uint8_t *out,const cqv_report *r,uint16_t radius) {
    if (radius && (!r || radius>CQV_WIFI_RADIUS_MAX || !(r->flags&CQV_HAS_FIX) ||
        (r->event!=CQV_ABNORMAL_FIX && r->event!=CQV_LOCATE_FIX && r->event!=CQV_SCHEDULE))) return 0;
    if (!cqv_pack_report(out,r)) return 0;
    if (!radius) return CQV_REPORT_SIZE;
    out[3]='2';
    cq4_put16(out+CQV_REPORT_SIZE,radius);
    return CQV_WIFI_REPORT_SIZE;
}

static bool field(const char **text,int64_t *out,int64_t min,uint32_t max,char end) {
    const char *p=*text;
    const bool negative=*p=='-';
    if (negative && min>=0) return false;
    if (negative) p++;
    if (*p<'0' || *p>'9' || (*p=='0' && (negative || (p[1]>='0' && p[1]<='9')))) return false;
    uint64_t value=0;
    do {
        value=value*10+(unsigned)(*p++-'0');
        if (value>max) return false;
    } while (*p>='0' && *p<='9');
    if (*p!=end) return false;
    *out=negative ? -(int64_t)value : (int64_t)value;
    if (*out<min) return false;
    *text=p+(end!=0);
    return true;
}

bool cqv_wifi_parse(const char *text,uint32_t boot,uint32_t seq,cqv_fix *fix,uint16_t *radius) {
    if (!boot || !seq || strncmp(text,"CQW1|",5)) return false;
    text+=5;
    int64_t b,s,lat,lng,radius_m,utc;
    if (!field(&text,&b,1,UINT32_MAX,'|') || b!=boot || !field(&text,&s,1,UINT32_MAX,'|') || s!=seq ||
        !field(&text,&lat,-900000000,900000000,'|') || !field(&text,&lng,-1800000000,1800000000,'|') ||
        !field(&text,&radius_m,1,CQV_WIFI_RADIUS_MAX,'|') || !field(&text,&utc,1704067200,UINT32_MAX,0)) return false;
    *fix=(cqv_fix){.lat_e7=(int32_t)lat,.lng_e7=(int32_t)lng,.utc=(uint32_t)utc};
    *radius=(uint16_t)radius_m;
    return true;
}

static bool accepted(const char *out,unsigned status,uint32_t boot,uint32_t seq) {
    if (status==204) return !*out;
    if (status==200) {
        if (!boot) {
            cqv_control ctl;
            return cqv_parse_control(out,&ctl) && ctl.now>=1704067200u && ctl.config.revision;
        }
        cqv_fix fix;
        uint16_t radius;
        return cqv_wifi_parse(out,boot,seq,&fix,&radius);
    }
    return status==400 || status==401 || status==403 || status==409 || status==413 || status==415 || status==429;
}

bool cqv_post_auto(const char *json,char out[CQV_MODEM_REPLY_MAX],unsigned *status,
    cqv_post_fn wifi,cqv_post_fn lte,uint32_t boot,uint32_t seq) {
    *status=0;
    *out=0;
    if (wifi && wifi(json,out,status) && accepted(out,*status,boot,seq)) return true;
    *status=0;
    *out=0;
    return lte(json,out,status) && accepted(out,*status,boot,seq);
}
