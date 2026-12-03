#include "cqv.h"
#include <limits.h>
#include <string.h>

static bool number(const char **p, uint32_t *v) {
    uint32_t n=0;
    const char *s=*p;
    if (*s<'0' || *s>'9') return false;
    do {
        unsigned d=(unsigned)(*s-'0');
        if (n>(UINT32_MAX-d)/10u) return false;
        n=n*10u+d;
        ++s;
    } while (*s>='0' && *s<='9');
    *v=n; *p=s; return true;
}
static bool delimiter(const char **p, char ch) {
    if (**p!=ch) return false;
    ++*p; return true;
}
static bool valid_config(const cqv_config *c) {
    bool nonzero=false;
    if (c->state>2 || c->interval<1 || c->interval>59 || c->schedule_count>CQV_MAX_SCHEDULES) return false;
    for (unsigned i=0;i<16;i++) nonzero |= c->key[i]!=0;
    if (nonzero != (c->state==2)) return false;
    for (unsigned i=0;i<c->schedule_count;i++)
        if (!c->schedules[i].days_mask || c->schedules[i].days_mask>127 || c->schedules[i].minute>1439) return false;
    return true;
}
static bool valid_control(const cqv_control *c) {
    return valid_config(&c->config) &&
        ((c->action=='N' && !c->id && !c->ttl) ||
         ((c->action=='S' || c->action=='C') && c->id && c->ttl>=1 && c->ttl<=900));
}
bool cqv_parse_control(const char *line, cqv_control *out) {
    if (!line || !out || strncmp(line,"CQV1|",5)) return false;
    const char *p=line+5;
    cqv_control c={0}; uint32_t n;
    if (!number(&p,&c.now) || !delimiter(&p,'|') || !number(&p,&c.config.revision) ||
        !delimiter(&p,'|') || !number(&p,&n) || n>2 || !delimiter(&p,'|')) return false;
    c.config.state=(uint8_t)n;
    for (unsigned i=0;i<16;i++) {
        unsigned v=0;
        for (unsigned j=0;j<2;j++) {
            unsigned char ch=(unsigned char)*p;
            if (!ch) return false;
            if (ch>='0' && ch<='9') v=(v<<4)|(unsigned)(ch-'0');
            else if (ch>='a' && ch<='f') v=(v<<4)|(unsigned)(ch-'a'+10);
            else return false;
            ++p;
        }
        c.config.key[i]=(uint8_t)v;
    }
    if (!delimiter(&p,'|') || !number(&p,&n) || n>UINT8_MAX || !delimiter(&p,'|')) return false;
    c.config.interval=(uint8_t)n;
    if (*p=='-') ++p;
    else {
        do {
            uint32_t days,minute;
            if (c.config.schedule_count==CQV_MAX_SCHEDULES || !number(&p,&days) || days>127 ||
                !delimiter(&p,':') || !number(&p,&minute) || minute>1439) return false;
            c.config.schedules[c.config.schedule_count++]=(cqv_schedule){(uint8_t)days,(uint16_t)minute};
            if (*p!=',') break;
            ++p;
        } while (true);
    }
    if (!delimiter(&p,'|') || !*p) return false;
    c.action=*p++;
    if (!delimiter(&p,'|') || !number(&p,&c.id) || !delimiter(&p,'|') ||
        !number(&p,&c.ttl) || *p || !valid_control(&c)) return false;
    *out=c; return true;
}
static bool same_config(const cqv_config *a, const cqv_config *b) {
    if (a->revision!=b->revision || a->state!=b->state || a->interval!=b->interval ||
        a->schedule_count!=b->schedule_count || memcmp(a->key,b->key,16)) return false;
    for (unsigned i=0;i<a->schedule_count;i++)
        if (a->schedules[i].days_mask!=b->schedules[i].days_mask ||
            a->schedules[i].minute!=b->schedules[i].minute) return false;
    return true;
}
static bool same_schedules(const cqv_config *a, const cqv_config *b) {
    if (a->schedule_count!=b->schedule_count) return false;
    for (unsigned i=0;i<a->schedule_count;i++)
        if (a->schedules[i].days_mask!=b->schedules[i].days_mask ||
            a->schedules[i].minute!=b->schedules[i].minute) return false;
    return true;
}
static uint64_t add_ms(uint64_t now, uint64_t delta) {
    return UINT64_MAX-now<delta ? UINT64_MAX : now+delta;
}
static bool send(cqv_state *s, uint8_t event, uint32_t ref, uint32_t *seq) {
    uint32_t ignored=0;
    return s->emit && s->emit(s->context,event,ref,seq ? seq : &ignored);
}
void cqv_init(cqv_state *s, cqv_emit_fn emit, void *context) {
    if (!s) return;
    memset(s,0,sizeof *s); s->emit=emit; s->context=context;
}
static bool end_locate(cqv_state *s, uint32_t ref) {
    if (!send(s,CQV_LOCATE_END,ref,NULL)) return false;
    s->locate_ending=false;
    return true;
}
bool cqv_apply_control(cqv_state *s, const cqv_control *c, uint64_t ms, uint32_t utc_now) {
    if (!s || !c || !valid_control(c) || c->now>utc_now ||
        (c->action!='N' && !c->now) || (s->time_seen && ms<s->last_ms)) return false;
    if (s->configured && (c->config.revision<s->config.revision ||
        (c->config.revision==s->config.revision && !same_config(&s->config,&c->config)))) return false;
    if (!s->configured || c->config.revision>s->config.revision) {
        if (!s->configured || !same_schedules(&s->config,&c->config)) {
            s->schedule_cursor=c->now ? c->now-1 : 0;
            s->schedule_clock=c->now!=0;
        }
        s->config=c->config; s->configured=true;
    }
    if (!s->schedule_clock && c->now) {
        s->schedule_cursor=c->now-1;
        s->schedule_clock=true;
    }
    s->time_seen=true;
    s->last_ms=ms;
    if (c->action=='N' || c->id<=s->last_command_id) return true;
    if (utc_now-c->now>=c->ttl) { s->last_command_id=c->id; return true; }
    if (s->locate_ending && !end_locate(s,s->locate_id)) return false;
    if (s->locate && ms>=s->locate_until) {
        s->locate=false; s->locate_ending=true;
        if (!end_locate(s,s->locate_id)) return false;
    }
    if (c->action=='C') {
        bool active=s->locate;
        s->locate=false;
        if (!end_locate(s,c->id)) { s->locate=active; return false; }
    } else {
        if (s->locate) {
            s->locate=false;
            if (!end_locate(s,s->locate_id)) { s->locate=true; return false; }
        }
        s->locate=true; s->locate_id=c->id;
        if (!send(s,CQV_LOCATE_START,c->id,NULL)) { s->locate=false; return false; }
        s->locate_due=add_ms(ms,60000); s->locate_until=add_ms(ms,900000);
    }
    s->last_command_id=c->id;
    return true;
}
static uint32_t next_schedule(const cqv_config *c, uint32_t after) {
    uint64_t first=(uint64_t)after+1, local=first+25200, day=local/86400;
    uint64_t best=(uint64_t)UINT32_MAX+1;
    for (unsigned i=0;i<c->schedule_count;i++) {
        for (unsigned d=0;d<=7;d++) {
            uint64_t date=day+d;
            unsigned weekday=(unsigned)((date+3)%7); /* 1970-01-01 Thursday */
            if (!(c->schedules[i].days_mask & (1u<<weekday))) continue;
            uint64_t local_at=date*86400+(uint64_t)c->schedules[i].minute*60;
            if (local_at<25200) continue;
            uint64_t at=local_at-25200;
            if (at>=first && at<best) { best=at; break; }
        }
    }
    return best>UINT32_MAX ? 0 : (uint32_t)best;
}
static void schedules(cqv_state *s, const cqv_sample *v) {
    if (!v->utc_valid) return;
    if (!s->schedule_clock) {
        s->schedule_cursor=v->utc ? v->utc-1 : 0;
        s->schedule_clock=true;
    }
    if (!v->online || v->utc<s->schedule_cursor) return;
    uint32_t at;
    while ((at=next_schedule(&s->config,s->schedule_cursor))!=0 && at<=v->utc) {
        uint8_t event=v->utc-at<60 ? CQV_SCHEDULE : CQV_SCHEDULE_MISSED;
        if (!send(s,event,at,NULL)) return;
        s->schedule_cursor=at;
    }
    s->schedule_cursor=v->utc;
}
uint8_t cqv_flags(const cqv_state *s, const cqv_sample *v) {
    if (!s || !v) return 0;
    uint8_t f=0;
    if (v->imu_valid) { f|=CQV_IMU_VALID; if (v->moving) f|=CQV_MOVING; }
    if (s->configured && s->config.state==2) {
        if (v->monitor==CQV_MONITOR_PRESENT) f|=CQV_MONITOR_SEEN|CQV_MONITOR_KNOWN;
        else if (v->monitor==CQV_MONITOR_ABSENT) f|=CQV_MONITOR_KNOWN;
    }
    if (s->abnormal) f|=CQV_ABNORMAL_ACTIVE;
    if (s->locate) f|=CQV_LOCATE_ACTIVE;
    return f;
}
void cqv_step(cqv_state *s, const cqv_sample *v) {
    if (!s || !v || !s->configured) return;
    if (s->time_seen && v->ms<s->last_ms) {
        s->motion_timing=s->still_timing=false;
        return; /* Reject a non-monotonic sample, do not rebase active deadlines. */
    }
    if (s->sampled && v->ms-s->last_sample_ms>CQV_IMU_GAP_MS)
        s->motion_timing=s->still_timing=false;
    s->sampled=s->time_seen=true; s->last_ms=s->last_sample_ms=v->ms;
    if (!v->imu_valid) s->motion_timing=s->still_timing=false;
    else if (v->moving) {
        s->still_timing=false;
        if (!s->motion_timing) { s->motion_timing=true; s->motion_since=v->ms; }
    } else {
        s->motion_timing=false;
        if (!s->still_timing) { s->still_timing=true; s->still_since=v->ms; }
    }
    bool absent=(s->config.state==0 && v->monitor==CQV_MONITOR_STANDALONE) ||
                (s->config.state==2 && v->monitor==CQV_MONITOR_ABSENT);
    bool present=s->config.state==2 && v->monitor==CQV_MONITOR_PRESENT;
    if (s->abnormal && (present || (s->still_timing && v->ms-s->still_since>=600000))) {
        s->abnormal=false;
        s->abnormal_ending=true;
    }
    if (s->abnormal_ending && send(s,CQV_ABNORMAL_END,s->abnormal_ref,NULL))
        s->abnormal_ending=false;
    if (!s->abnormal && !s->abnormal_ending && absent && s->motion_timing && v->ms-s->motion_since>=3000) {
        uint32_t seq=0;
        s->abnormal=true;
        if (send(s,CQV_ABNORMAL_START,0,&seq)) {
            s->abnormal_ref=seq;
            s->abnormal_due=add_ms(v->ms,(uint64_t)s->config.interval*60000);
        } else s->abnormal=false;
    }
    if (s->abnormal && v->ms>=s->abnormal_due &&
        send(s,CQV_ABNORMAL_FIX,s->abnormal_ref,NULL))
        s->abnormal_due=add_ms(v->ms,(uint64_t)s->config.interval*60000);
    if (s->locate && v->ms>=s->locate_until) {
        s->locate=false;
        s->locate_ending=true;
    }
    if (s->locate_ending) (void)end_locate(s,s->locate_id);
    if (s->locate && v->ms>=s->locate_due && send(s,CQV_LOCATE_FIX,s->locate_id,NULL))
        s->locate_due=add_ms(v->ms,60000);
    schedules(s,v);
}
static void le32(uint8_t *p,uint32_t v) {
    p[0]=(uint8_t)v; p[1]=(uint8_t)(v>>8); p[2]=(uint8_t)(v>>16); p[3]=(uint8_t)(v>>24);
}
bool cqv_pack_report(uint8_t out[CQV_REPORT_SIZE], const cqv_report *r) {
    if (!out || !r || !r->generation || r->generation>INT32_MAX || !r->boot || !r->seq ||
        r->event>CQV_SCHEDULE_MISSED || (r->event!=CQV_STATUS && !r->ref) ||
        (r->battery_mv && (r->battery_mv<2500 || r->battery_mv>4500))) return false;
    if ((r->flags&CQV_HAS_FIX) && (r->fix_utc<1704067200u || r->lat_e7 < -900000000 || r->lat_e7>900000000 ||
        r->lng_e7 < -1800000000 || r->lng_e7>1800000000)) return false;
    uint8_t b[CQV_REPORT_SIZE]={ 'C','Q','T','1' };
    b[4]=(uint8_t)(r->generation>>24); b[5]=(uint8_t)(r->generation>>16);
    b[6]=(uint8_t)(r->generation>>8); b[7]=(uint8_t)r->generation;
    le32(b+8,r->boot); le32(b+12,r->seq); le32(b+16,r->revision);
    b[20]=r->event; b[21]=r->flags; b[22]=(uint8_t)r->battery_mv; b[23]=(uint8_t)(r->battery_mv>>8);
    if (r->flags&CQV_HAS_FIX) { le32(b+24,(uint32_t)r->lat_e7); le32(b+28,(uint32_t)r->lng_e7); le32(b+32,r->fix_utc); }
    if (r->event!=CQV_STATUS) le32(b+36,r->ref);
    memcpy(out,b,sizeof b); return true;
}
