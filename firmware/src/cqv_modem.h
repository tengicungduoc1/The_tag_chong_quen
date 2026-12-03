#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifndef CQV_MODEM_DEBUG
#define CQV_MODEM_DEBUG 0
#endif

enum { CQV_MODEM_REPLY_MAX=256 };
typedef struct { int32_t lat_e7,lng_e7; uint32_t utc; } cqv_fix;
typedef enum { CQV_FIX_NONE,CQV_FIX_OK,CQV_FIX_UNSUPPORTED } cqv_fix_result;

/* One FreeRTOS task owns these operations. Never call from the BLE host. */
bool cqv_modem_init(void);
const char *cqv_modem_endpoint(void);
bool cqv_modem_post(const char *json, char response[CQV_MODEM_REPLY_MAX], unsigned *status);
cqv_fix_result cqv_modem_fix(cqv_fix *fix, unsigned wait_s);
uint16_t cqv_modem_battery(void);
void cqv_modem_idle(void);
