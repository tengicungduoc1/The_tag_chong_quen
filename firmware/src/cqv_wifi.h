#pragma once
#include "cqv_wifi_core.h"

/* Only the I/O task owns Wi-Fi and sockets. Config runs on the BLE host. */
size_t cqv_wifi_scan(cqv_ap aps[CQV_WIFI_AP_LIMIT]);
bool cqv_wifi_post(const char *json,char out[CQV_MODEM_REPLY_MAX],unsigned *status);
void cqv_wifi_owner(uint32_t generation,const uint8_t cap[16]);
void cqv_wifi_idle(void);
uint32_t cqv_wifi_rf_stamp(void);

void cqv_wifi_cancel(void);
size_t cqv_wifi_configure(uint8_t command,const uint8_t *input,uint8_t *out,uint32_t now,
    uint32_t generation,const uint8_t cap[16]);
