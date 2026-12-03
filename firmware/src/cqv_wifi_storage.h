#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { CQV_WIFI_NONCE=12, CQV_WIFI_PLAIN=97, CQV_WIFI_TAG=16 };
#define CQV_WIFI_RECORD_KEY "wifi_v1"
typedef struct { uint32_t generation; uint8_t sealed[CQV_WIFI_NONCE+CQV_WIFI_PLAIN+CQV_WIFI_TAG]; } cqv_wifi_saved;
bool cqv_wifi_settings_valid(const uint8_t plain[CQV_WIFI_PLAIN]);
bool cqv_wifi_open(const cqv_wifi_saved *record,const uint8_t capability[16],uint8_t plain[CQV_WIFI_PLAIN]);
bool cqv_wifi_challenge(const uint8_t capability[16],const uint8_t client[12],const uint8_t device[12],uint8_t proof[16]);
bool cqv_wifi_ack(const uint8_t capability[16],const uint8_t nonce[12],const uint8_t tag[16],uint8_t ack[16]);
