#pragma once
#include "claim3.h"
#include "cq4_history.h"

#define CQ4_CAP_SIZE 16
#define CQ4_CONFIG_SIZE 24
#define CQ4_ACK_SIZE 68
#define CQ4_RADIO_SIZE 24
#define CQ4_RADIO_BODY 16
#define CQ4_RADIO_MARKER 0xa4
#define CQ4_RADIO_MOVING 0x10
#define CQ4_RADIO_MUTED 0x20
#define CQ4_RADIO_CANDIDATE 0x40
#define CQ4_RADIO_LEADER 0x80

enum { CQ4_APPLY=0x10, CQ4_STATUS=0x11, CQ4_RING=0x12, CQ4_HISTORY=0x13, CQ4_HISTORY_ACK=0x14, CQV_MONITOR=0x15,
       CQV_WIFI_BEGIN=0x16, CQV_WIFI_SET=0x17 };
#define CQV_WIFI_SET_SIZE 113
#define CQV_MONITOR_SIZE 20
#define CQ4_HISTORY_REPLY_SIZE (1+CQ4_HISTORY_RECORD_SIZE)
enum { CQ4_KEY_AT=4, CQ4_MASK_AT=20, CQ4_SLOT_AT=22, CQ4_TX_AT=23 };

typedef struct {
#if defined(CQ_VEHICLE) && CQ_VEHICLE && defined(CQV_WIFI_ENABLED) && CQV_WIFI_ENABLED
    uint8_t data[CQV_WIFI_SET_SIZE];
#else
    uint8_t data[CQ4_CAP_SIZE+CQ4_CONFIG_SIZE];
#endif
    uint8_t out[CQ4_HISTORY_REPLY_SIZE];
    uint32_t at;
    uint8_t cmd, received, status, length, offset;
    bool selected;
} cq4_ops;

static inline uint16_t cq4_le16(const uint8_t *p) {
    return (uint16_t)(p[0] | (uint16_t)p[1] << 8);
}
static inline uint32_t cq4_le32(const uint8_t *p) {
    return (uint32_t)cq4_le16(p) | (uint32_t)cq4_le16(p+2) << 16;
}
static inline void cq4_put16(uint8_t *p, uint16_t v) { p[0]=v; p[1]=v>>8; }
static inline void cq4_put32(uint8_t *p, uint32_t v) { cq4_put16(p,v); cq4_put16(p+2,v>>16); }
static inline bool cq4_nonzero(const uint8_t *p, size_t n) {
    uint8_t bits=0;
    while(n--) bits |= *p++;
    return bits!=0;
}

// 1: new valid version, 0: exact retry, -1: incompatible or malformed.
int cq4_config_decide(const uint8_t old[CQ4_CONFIG_SIZE], const uint8_t next[CQ4_CONFIG_SIZE]);
void cq4_ops_close(cq4_ops *s);
// nearby may be NULL/zero (disabled); if nonzero it must differ from cap.
// Only cap authorizes APPLY. Nearby can read, ring and transfer signed history.
bool cq4_ops_write(cq4_ops *s, const uint8_t *frame, size_t n, uint32_t now,
                   const uint8_t cap[CQ4_CAP_SIZE], const uint8_t nearby[CQ4_CAP_SIZE],
                   size_t (*execute)(uint8_t, const uint8_t *, uint8_t *));
size_t cq4_ops_read(cq4_ops *s, uint8_t out[CQ_CLAIM_FRAME_SIZE], uint32_t now);

typedef struct {
    uint32_t boot, seq, episode;
    uint16_t missing;
    uint8_t slot, flags;
} cq4_peer;

// Decode only AFTER verifying the frame MAC. Check membership and replay per peer.
void cq4_radio_pack(uint8_t out[CQ4_RADIO_SIZE], const cq4_peer *p);
bool cq4_radio_accept(cq4_peer *last, const uint8_t in[CQ4_RADIO_SIZE], uint16_t members, unsigned self);
uint64_t cq4_stamp(uint32_t boot, uint32_t seq);
bool cq4_radio_mute(const cq4_peer *peer, uint16_t local_missing, uint64_t closed);
