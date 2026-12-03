#pragma once
#include "cqv.h"
#include "cqv_modem.h"
#include <stddef.h>

enum { CQV_WIFI_AP_LIMIT=8, CQV_WIFI_SCAN_MAX=16+7*CQV_WIFI_AP_LIMIT,
       CQV_WIFI_RADIUS_MAX=150, CQV_WIFI_REPORT_SIZE=42 };
typedef struct { uint8_t bssid[6]; int8_t rssi; } cqv_ap;
size_t cqv_pack_scan(uint8_t *out,uint32_t generation,uint32_t boot,uint32_t seq,const cqv_ap *aps,size_t count);
size_t cqv_pack_located(uint8_t *out,const cqv_report *report,uint16_t radius);
bool cqv_wifi_parse(const char *text,uint32_t boot,uint32_t seq,cqv_fix *fix,uint16_t *radius);
/* Same sealed request on both uplinks. boot==0 for telemetry, >0 for Wi-Fi lookup. */
typedef bool (*cqv_post_fn)(const char *,char *,unsigned *);
bool cqv_post_auto(const char *json,char out[CQV_MODEM_REPLY_MAX],unsigned *status,
    cqv_post_fn wifi,cqv_post_fn lte,uint32_t boot,uint32_t seq);
