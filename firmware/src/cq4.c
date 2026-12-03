#include "cq4.h"
#include <string.h>

enum { OPS_TIMEOUT_MS=10000 };

int cq4_config_decide(const uint8_t old[CQ4_CONFIG_SIZE], const uint8_t next[CQ4_CONFIG_SIZE]) {
    const uint32_t v=cq4_le32(next), previous=cq4_le32(old);
    const uint16_t mask=cq4_le16(next+CQ4_MASK_AT);
    const unsigned slot=next[CQ4_SLOT_AT];
    const bool key=cq4_nonzero(next+CQ4_KEY_AT,16);
    if (!v || v<previous || next[CQ4_TX_AT]>2) return -1;
    if (mask ? slot>=16 || !(mask & (1u<<slot)) || !key : slot || key) return -1;
    if (v==previous) return memcmp(old,next,CQ4_CONFIG_SIZE) ? -1 : 0;
    // A shared radio key is one membership epoch (versions themselves are per tag).
    if (mask && cq4_le16(old+CQ4_MASK_AT) && !memcmp(old+CQ4_KEY_AT,next+CQ4_KEY_AT,16) &&
        memcmp(old+CQ4_MASK_AT,next+CQ4_MASK_AT,3)) return -1;
    return 1;
}

void cq4_ops_close(cq4_ops *s) {
    memset(s,0,sizeof *s);
    s->status=CQ_CLAIM_REJECTED;
}
static void expire(cq4_ops *s, uint32_t now) {
    if (s->cmd && now-s->at>=OPS_TIMEOUT_MS) {
        cq4_ops_close(s);
        s->status=CQ_CLAIM_EXPIRED;
    }
}
static bool equal_cap(const uint8_t *a, const uint8_t *b) {
    uint8_t diff=0;
    for (unsigned i=0;i<CQ4_CAP_SIZE;i++) diff |= a[i]^b[i];
    return diff==0;
}
bool cq4_ops_write(cq4_ops *s, const uint8_t *frame, size_t n, uint32_t now,
                  const uint8_t cap[CQ4_CAP_SIZE], const uint8_t nearby[CQ4_CAP_SIZE],
                  size_t (*execute)(uint8_t,const uint8_t *,uint8_t *)) {
    expire(s,now);
    if (n<2 || n>CQ_CLAIM_FRAME_SIZE) goto reject;
    const uint8_t cmd=frame[0], off=frame[1];
    if (cmd==8) {
        if (n!=2 || (s->status==CQ_CLAIM_READY ? off>=s->length : off!=0)) goto reject;
        s->offset=off;
        s->selected=true;
        return true;
    }
    if (!cap || !cq4_nonzero(cap,CQ4_CAP_SIZE) || n<3 || cmd<CQ4_APPLY || cmd>CQV_WIFI_SET) goto reject;
    const bool wifi=cmd>=CQV_WIFI_BEGIN;
    if (wifi && sizeof s->data<CQV_WIFI_SET_SIZE) goto reject;
    const bool scoped=nearby && cq4_nonzero(nearby,CQ4_CAP_SIZE);
    if (scoped && equal_cap(cap,nearby)) goto reject;
    const size_t total=wifi ? (cmd==CQV_WIFI_BEGIN ? 12 : CQV_WIFI_SET_SIZE) : CQ4_CAP_SIZE + (cmd==CQ4_APPLY ? CQ4_CONFIG_SIZE :
        cmd==CQ4_HISTORY_ACK ? CQ4_HISTORY_ID_SIZE : cmd==CQV_MONITOR ? CQV_MONITOR_SIZE : 0);
    if ((size_t)off+n-2>total) goto reject;
    if (!off) {
        cq4_ops_close(s);
        s->cmd=cmd;
        s->at=now;
        s->status=CQ_CLAIM_WAITING;
    }
    if (s->status==CQ_CLAIM_EXPIRED) return true;
    if (cmd!=s->cmd || off!=s->received || s->status!=CQ_CLAIM_WAITING) goto reject;
    s->selected=false;
    memcpy(s->data+off,frame+2,n-2);
    s->received+=n-2;
    if (s->received==total) {
        // Wi-Fi requests carry a one-use authenticated ciphertext, checked in the vehicle handler.
        const bool full=wifi || equal_cap(s->data,cap);
        const bool limited=!wifi && cmd!=CQ4_APPLY && cmd!=CQV_MONITOR && scoped && equal_cap(s->data,nearby);
        const size_t len=(full | limited) ? execute(cmd,s->data,s->out) : 0;
        memset(s->data,0,sizeof s->data);
        s->length=len<=sizeof s->out ? len : 0;
        s->status=s->length ? CQ_CLAIM_READY : CQ_CLAIM_REJECTED;
    }
    return true;
reject:
    cq4_ops_close(s);
    return false;
}
size_t cq4_ops_read(cq4_ops *s, uint8_t out[CQ_CLAIM_FRAME_SIZE], uint32_t now) {
    const bool selected=s->selected;
    expire(s,now);
    out[0]=selected ? s->status : CQ_CLAIM_REJECTED;
    out[1]=out[2]=0;
    if (out[0]!=CQ_CLAIM_READY) return 3;
    out[1]=s->length;
    out[2]=s->offset;
    size_t n=s->length-s->offset;
    if (n>17) n=17;
    memcpy(out+3,s->out+s->offset,n);
    return n+3;
}

uint64_t cq4_stamp(uint32_t boot,uint32_t seq) { return ((uint64_t)boot<<32)|seq; }
void cq4_radio_pack(uint8_t out[CQ4_RADIO_SIZE], const cq4_peer *p) {
    out[0]=CQ4_RADIO_MARKER;
    out[1]=p->slot | p->flags;
    cq4_put32(out+2,p->boot);
    cq4_put32(out+6,p->seq);
    cq4_put32(out+10,p->episode);
    cq4_put16(out+14,p->missing);
}
bool cq4_radio_accept(cq4_peer *last,const uint8_t in[CQ4_RADIO_SIZE],uint16_t members,unsigned self) {
    const unsigned slot=in[1]&15;
    const uint16_t bit=(uint16_t)(1u<<slot);
    if (in[0]!=CQ4_RADIO_MARKER || slot==self || !(bit&members)) return false;
    const cq4_peer p={.boot=cq4_le32(in+2),.seq=cq4_le32(in+6),.episode=cq4_le32(in+10),
                      .missing=cq4_le16(in+14),.slot=slot,.flags=in[1]&0xf0};
    if (!p.boot || !p.seq || p.episode>p.seq || (p.missing&(~members|bit)) ||
        (!p.episode && (p.missing || (p.flags&~CQ4_RADIO_MOVING))) ||
        ((p.flags&~CQ4_RADIO_MOVING) && !p.missing) ||
        ((p.flags&CQ4_RADIO_LEADER) && !(p.flags&CQ4_RADIO_CANDIDATE)) ||
        cq4_stamp(p.boot,p.seq)<=cq4_stamp(last->boot,last->seq)) return false;
    *last=p;
    return true;
}
bool cq4_radio_mute(const cq4_peer *p,uint16_t local_missing,uint64_t closed) {
    return p->episode && (p->flags&CQ4_RADIO_MUTED) && (p->missing&local_missing) &&
           cq4_stamp(p->boot,p->episode)>closed;
}
