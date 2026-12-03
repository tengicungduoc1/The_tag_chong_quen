#pragma once
#include "cq4.h"
#ifndef CQ_VEHICLE
#define CQ_VEHICLE 0
#endif
const uint8_t *cqv_monitor_key(void);
bool cqv_monitor_save(const uint8_t config[CQV_MONITOR_SIZE],uint8_t ack[CQ4_ACK_SIZE]);
bool cqv_report_seal(const uint8_t *report,size_t length,uint8_t digest[32],uint8_t signature[64]);
uint32_t cqv_generation(void);

// All calls are serialized on the NimBLE host queue after RF startup.
bool cq4_identity_start(void);
bool cq4_legacy_waiting(void);
bool cq4_recover_legacy(void);
bool cq4_ready(void);
bool cq4_owned(void);
const uint8_t *cq4_cap(void);
const uint8_t *cq4_nearby_cap(void);
const uint8_t *cq4_config(void);
uint32_t cq4_boot(void);
void cq4_ble_address(uint8_t out[6]);
void cq4_label(char name[20]);
void cq4_discovery(uint8_t manufacturer[11]);
void cq4_hint(uint8_t out[69]);
void cq4_claim_sample(cq_claim3 *claim,uint32_t now,bool down);
// Stage only after a physical long press. Resume after NVS init and before NimBLE init.
bool cq4_reset(void);
bool cq4_resume_reset(void);
bool cq4_save_config(const uint8_t config[CQ4_CONFIG_SIZE],uint8_t ack[CQ4_ACK_SIZE]);
void cq4_record_window(uint32_t now, uint16_t self, uint16_t members,
                       uint16_t previous_missing,uint16_t missing);
size_t cq4_read_history(uint8_t out[CQ4_HISTORY_REPLY_SIZE]);
bool cq4_commit_history_ack(const uint8_t cursor[CQ4_HISTORY_ID_SIZE]);
