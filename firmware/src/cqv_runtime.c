#include "cqv_runtime.h"
#include "ownership_esp.h"
#if CQ_VEHICLE
#include "cqv.h"
#include "cqv_modem.h"
#if CQV_WIFI_ENABLED
#include "cqv_wifi.h"
#include "mbedtls/platform_util.h"
#endif
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "nvs.h"
#include "psa/crypto.h"
#include <stdio.h>
#include <string.h>

#define MAC_ALG PSA_ALG_TRUNCATED_MAC(PSA_ALG_HMAC(PSA_ALG_SHA_256),8)
enum { OUTBOX=8, POLL_MS=120000, RADIO_FRESH=4500, MISSING_WINDOWS=3 };
static const char *const tag="cq-vehicle";
#if CQV_WIFI_ENABLED
enum { JSON_MAX=384, WIRE_MAX=CQV_WIFI_SCAN_MAX };
#else
enum { JSON_MAX=320, WIRE_MAX=CQV_REPORT_SIZE };
#endif
typedef struct {
    cqv_report report;
    char json[JSON_MAX];
    bool wants_fix;
#if CQV_WIFI_ENABLED
    uint16_t radius;
#endif
} pending;
typedef struct {
    uint32_t generation,seq;
    bool fix;
    char json[JSON_MAX];
#if CQV_WIFI_ENABLED
    uint32_t boot;
    uint8_t cap[16];
#endif
} io_job;
typedef struct {
    uint32_t generation,seq;
    bool fix,ok;
    unsigned status;
    cqv_fix_result fix_result;
    cqv_fix point;
    uint16_t battery;
#if CQV_WIFI_ENABLED
    uint16_t radius;
#endif
    uint64_t sent_ms,received_ms;
    char response[CQV_MODEM_REPLY_MAX];
} io_result;
typedef struct { uint32_t generation,last_command; cqv_config config; } persisted;
static cqv_state state;
static cqv_sample inputs;
static pending fifo[OUTBOX];
static unsigned count, attempt;
static uint32_t generation, seq, utc_base;
static uint64_t utc_ms, next_poll, retry, last_ok;
static uint16_t battery;
static bool busy, gnss_unsupported, warn_queue, storage_open;
static nvs_handle_t store;
static QueueHandle_t jobs, results;
static unsigned hits,misses;
static bool seen_window;
static uint32_t last_seen,last_window, last_boot,last_seq;
static uint8_t live_key[16];
static mbedtls_svc_key_id_t key;

static uint64_t ms_now(void) { return (uint64_t)esp_timer_get_time()/1000; }
static uint32_t utc_at(uint64_t ms) {
    if (!utc_base || ms<utc_ms) return 0;
    const uint64_t utc=utc_base+(ms-utc_ms)/1000;
    return utc<=UINT32_MAX ? (uint32_t)utc : 0;
}
#if CQV_WIFI_ENABLED
typedef struct {
    uint32_t generation,seq;
    size_t n;
    uint8_t wire[CQV_WIFI_SCAN_MAX];
} scan_request;
typedef struct { uint32_t generation,seq; char json[JSON_MAX]; } scan_response;
static QueueHandle_t scans,seals;
static bool seal_wire(char json[JSON_MAX],const uint8_t *wire,size_t n);

static bool position_wifi(const io_job *job,io_result *out) {
    if (!cqv_modem_endpoint()) return false;
    scan_request scan={.generation=job->generation,.seq=job->seq};
    cqv_ap aps[CQV_WIFI_AP_LIMIT];
    const size_t n=cqv_wifi_scan(aps);
    scan.n=cqv_pack_scan(scan.wire,job->generation,job->boot,job->seq,aps,n);
    scan_response sealed;
    xQueueReset(seals);
    if (!scan.n || xQueueSend(scans,&scan,0)!=pdTRUE ||
        xQueueReceive(seals,&sealed,pdMS_TO_TICKS(300))!=pdTRUE || !sealed.json[0] ||
        sealed.generation!=job->generation || sealed.seq!=job->seq) {
        cqv_wifi_idle();
        return false;
    }
    char response[CQV_MODEM_REPLY_MAX];
    unsigned status;
    return cqv_post_auto(sealed.json,response,&status,cqv_wifi_post,cqv_modem_post,job->boot,job->seq) &&
        status==200 && cqv_wifi_parse(response,job->boot,job->seq,&out->point,&out->radius);
}
#endif
static void io_task(void *arg) {
    (void)arg;
#if CQV_MODEM_DEBUG
    // ponytail: boot-only bench probe on the existing UART owner; no diagnostic cloud writes.
    vTaskDelay(pdMS_TO_TICKS(3000));
    puts("CQVDBG profile=special-c3-gnss-debug agps=on log=usb probe=boot fix_budget_s=300");
    fflush(stdout);
    cqv_fix point;
    const cqv_fix_result probe=cqv_modem_fix(&point,300);
    printf("CQVDBG probe_done=%s modem_mv=%u\n",
        probe==CQV_FIX_OK ? "fix" : probe==CQV_FIX_UNSUPPORTED ? "gnss-command-rejected" : "no-fix",
        (unsigned)cqv_modem_battery());
    fflush(stdout);
#endif
    io_job job;
    while (xQueueReceive(jobs,&job,portMAX_DELAY)==pdTRUE) {
        io_result out={.generation=job.generation,.seq=job.seq,.fix=job.fix,.sent_ms=ms_now()};
#if CQV_WIFI_ENABLED
        cqv_wifi_owner(job.generation,job.cap);
        mbedtls_platform_zeroize(job.cap,sizeof job.cap);
        if (job.fix) {
            if (position_wifi(&job,&out)) out.fix_result=CQV_FIX_OK;
            else out.fix_result=cqv_modem_fix(&out.point,40);
        } else {
            out.ok=cqv_post_auto(job.json,out.response,&out.status,cqv_wifi_post,cqv_modem_post,0,0);
        }
        cqv_wifi_owner(0,NULL);
        cqv_wifi_idle();
#else
        if (job.fix) {
            out.fix_result=cqv_modem_fix(&out.point,40);
        } else {
            out.ok=cqv_modem_post(job.json,out.response,&out.status);
        }
#endif
        out.received_ms=ms_now();
        if (job.fix || (out.ok && out.status==200)) out.battery=cqv_modem_battery();
        cqv_modem_idle();
        xQueueSend(results,&out,portMAX_DELAY);
    }
    vTaskDelete(NULL);
}
void cqv_runtime_start(void) {
    jobs=xQueueCreate(1,sizeof(io_job));
    results=xQueueCreate(1,sizeof(io_result));
    storage_open=nvs_open("cqv_runtime",NVS_READWRITE,&store)==ESP_OK;
#if CQV_WIFI_ENABLED
    scans=xQueueCreate(1,sizeof(scan_request));
    seals=xQueueCreate(1,sizeof(scan_response));
    const bool extra=scans && seals;
    const unsigned stack=8192;
#else
    const bool extra=true;
    const unsigned stack=6144;
#endif
    if (!jobs || !results || !extra || xTaskCreate(io_task,"cqv-modem",stack,NULL,4,NULL)!=pdPASS) {
        if (jobs) vQueueDelete(jobs);
        if (results) vQueueDelete(results);
#if CQV_WIFI_ENABLED
        if (scans) vQueueDelete(scans);
        if (seals) vQueueDelete(seals);
        scans=seals=NULL;
#endif
        jobs=results=NULL;
        ESP_LOGE(tag,"Modem task unavailable");
    }
}
static void rekey(void) {
    const uint8_t *wanted=state.config.key;
    if (!memcmp(live_key,wanted,16) && (!mbedtls_svc_key_id_is_null(key) || !cq4_nonzero(wanted,16))) return;
    if (!mbedtls_svc_key_id_is_null(key)) (void)psa_destroy_key(key);
    key=MBEDTLS_SVC_KEY_ID_INIT;
    seen_window=false;
    hits=misses=0;
    last_seen=last_window=last_boot=last_seq=0;
    memcpy(live_key,wanted,16);
    if (!state.configured || state.config.state!=2) return;
    psa_key_attributes_t a=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a,PSA_KEY_TYPE_HMAC);
    psa_set_key_bits(&a,128);
    psa_set_key_algorithm(&a,MAC_ALG);
    psa_set_key_usage_flags(&a,PSA_KEY_USAGE_VERIFY_MESSAGE);
    if (psa_import_key(&a,wanted,16,&key)!=PSA_SUCCESS) key=MBEDTLS_SVC_KEY_ID_INIT;
}
bool cqv_runtime_seeking(void) {
    return generation && state.configured && state.config.state==2 && !mbedtls_svc_key_id_is_null(key);
}
void cqv_runtime_beacon(const uint8_t p[17],uint32_t now) {
    if (!cqv_runtime_seeking() || p[0]!=0xa5) return;
    const uint32_t boot=cq4_le32(p+1), num=cq4_le32(p+5);
    if (!boot || !num || cq4_stamp(boot,num)<=cq4_stamp(last_boot,last_seq) ||
        psa_mac_verify(key,MAC_ALG,p,9,p+9,8)!=PSA_SUCCESS) return;
    // Require more than a single sample and never infer absence from dropped scans.
    if (!hits || now-last_seen>RADIO_FRESH) hits=0;
    if (hits<2) ++hits;
    last_seen=now;
    last_boot=boot;
    last_seq=num;
    seen_window=true;
    misses=0;
}
void cqv_runtime_window(uint32_t now,bool valid) {
    if (!cqv_runtime_seeking()) return;
    if (valid) {
        last_window=now;
        if (!seen_window && misses<MISSING_WINDOWS) ++misses;
    } else misses=0;
    seen_window=false;
}
static cqv_monitor presence(uint32_t now) {
    if (state.configured && state.config.state==0) return CQV_MONITOR_STANDALONE;
    if (!cqv_runtime_seeking()) return CQV_MONITOR_PENDING;
    if (hits && now-last_seen<=RADIO_FRESH) return hits>=2 ? CQV_MONITOR_PRESENT : CQV_MONITOR_PENDING;
    return misses>=MISSING_WINDOWS && now-last_window<=RADIO_FRESH ? CQV_MONITOR_ABSENT : CQV_MONITOR_PENDING;
}
static bool point_event(uint8_t kind) {
    return kind==CQV_ABNORMAL_FIX || kind==CQV_LOCATE_FIX || kind==CQV_SCHEDULE;
}
static bool enqueue(uint8_t kind,uint32_t ref,uint32_t *out_seq) {
    const bool point=point_event(kind);
    if (count>=OUTBOX || seq==UINT32_MAX || (point && count>=OUTBOX-2)) {
        if (!warn_queue) { ESP_LOGW(tag,"Vehicle event queue busy"); warn_queue=true; }
        return false;
    }
    const uint32_t next=++seq;
    uint8_t flags=cqv_flags(&state,&inputs);
    if (gnss_unsupported) flags|=CQV_GNSS_UNSUPPORTED;
    fifo[count++]=(pending){.wants_fix=point,.report={.generation=generation,.boot=cq4_boot(),.seq=next,
        .revision=state.config.revision,.event=kind,.flags=flags,.battery_mv=battery,
        .ref=kind==CQV_ABNORMAL_START ? next : ref}};
    *out_seq=next;
    return true;
}
static bool emit_event(void *data,uint8_t kind,uint32_t ref,uint32_t *out_seq) {
    (void)data;
    if (!enqueue(kind,ref,out_seq)) return false;
    if (kind==CQV_ABNORMAL_START || kind==CQV_LOCATE_START) {
        uint32_t next;
        (void)enqueue(kind==CQV_ABNORMAL_START?CQV_ABNORMAL_FIX:CQV_LOCATE_FIX,
            kind==CQV_ABNORMAL_START?*out_seq:ref,&next);
    }
    return true;
}
static void restore(void) {
    if (!storage_open) return;
    persisted p={0};
    size_t n=sizeof p;
    if (nvs_get_blob(store,"site_v1",&p,&n)==ESP_OK && n==sizeof p && p.generation==generation && p.config.revision) {
        const cqv_control ctl={.config=p.config,.action='N'};
        if (cqv_apply_control(&state,&ctl,0,0)) state.last_command_id=p.last_command;
    }
}
static void reset(uint32_t next,uint64_t ms) {
    generation=next;
    seq=0;
    count=attempt=0;
    last_ok=retry=utc_ms=0;
    utc_base=0;
    battery=0;
    next_poll=ms;
    memset(fifo,0,sizeof fifo);
    cqv_init(&state,emit_event,NULL);
    if (next) restore();
    rekey();
}
static bool persist(void) {
    if (!storage_open) return false;
    const persisted value={.generation=generation,.last_command=state.last_command_id,.config=state.config};
    persisted check={0};
    size_t n=sizeof check;
    return nvs_set_blob(store,"site_v1",&value,sizeof value)==ESP_OK && nvs_commit(store)==ESP_OK &&
        nvs_get_blob(store,"site_v1",&check,&n)==ESP_OK && n==sizeof check &&
        check.generation==value.generation && check.last_command==value.last_command &&
        !memcmp(check.config.key,value.config.key,16) && check.config.revision==value.config.revision;
}
static void hex(char *dst,const uint8_t *b,size_t n) {
    static const char digits[]="0123456789abcdef";
    for (size_t i=0;i<n;i++) { *dst++=digits[b[i]>>4]; *dst++=digits[b[i]&15]; }
    *dst=0;
}
static bool seal_wire(char json[JSON_MAX],const uint8_t *wire,size_t length) {
    uint8_t did[32],sig[64];
    if (length>WIRE_MAX || !cqv_report_seal(wire,length,did,sig)) return false;
    char d[65],r[WIRE_MAX*2+1],s[129];
    hex(d,did,sizeof did); hex(r,wire,length); hex(s,sig,sizeof sig);
    const int n=snprintf(json,JSON_MAX,"{\"device\":\"%s\",\"report\":\"%s\",\"signature\":\"%s\"}",d,r,s);
    if (n>0 && n<JSON_MAX) return true;
    json[0]=0;
    return false;
}
#if CQV_WIFI_ENABLED
static void serve_scan(void) {
    scan_request scan;
    if (xQueueReceive(scans,&scan,0)!=pdTRUE) return;
    scan_response sealed={.generation=scan.generation,.seq=scan.seq};
    if (busy && count && fifo[0].wants_fix && scan.generation==generation && scan.seq==fifo[0].report.seq)
        (void)seal_wire(sealed.json,scan.wire,scan.n);
    (void)xQueueOverwrite(seals,&sealed);
}
#endif
static bool seal(pending *item) {
    if (*item->json) return true;
    uint8_t bytes[WIRE_MAX];
#if CQV_WIFI_ENABLED
    const size_t length=cqv_pack_located(bytes,&item->report,item->radius);
#else
    const size_t length=cqv_pack_report(bytes,&item->report) ? CQV_REPORT_SIZE : 0;
#endif
    return length && seal_wire(item->json,bytes,length);
}
static void shift(void) {
    if (count) --count;
    memmove(fifo,fifo+1,count*sizeof *fifo);
    memset(fifo+count,0,sizeof *fifo);
    warn_queue=false;
}
static void control(const io_result *r,uint64_t ms) {
    cqv_control ctl;
    if (r->status!=200 || !cqv_parse_control(r->response,&ctl) || ctl.now<1704067200u || !ctl.config.revision) return;
    const uint64_t age_ms=ms-r->sent_ms;
    const uint64_t age=(age_ms+999)/1000; // Upper bound: includes network registration and reading; never extend TTL.
    uint32_t utc=utc_at(ms);
    const uint32_t received=ctl.now+(uint32_t)((ms-r->received_ms)/1000);
    if (!utc || (int64_t)utc-received > 10 || (int64_t)received-utc > 10) utc=received;
    utc_ms=ms; utc_base=utc;
    if (ctl.action!='N') {
        const uint64_t upper=(uint64_t)ctl.now+age;
        if (upper>utc && upper<=UINT32_MAX) utc=(uint32_t)upper;
    }
    // Do not accept commands under two reserved alert slots if they cannot be recorded.
    if (ctl.action!='N' && (count>=OUTBOX-2 || !storage_open)) { ctl.action='N'; ctl.id=ctl.ttl=0; }
    const cqv_state before=state;
    const unsigned old_count=count;
    const uint32_t old_seq=seq;
    (void)cqv_apply_control(&state,&ctl,ms,utc);
    if ((!before.configured || state.config.revision!=before.config.revision || state.last_command_id!=before.last_command_id) && !persist()) {
        memset(fifo+old_count,0,(count-old_count)*sizeof *fifo);
        count=old_count;
        seq=old_seq;
        state=before;
    }
    rekey();
}
static void harvest(uint64_t now) {
    io_result r;
    if (xQueueReceive(results,&r,0)!=pdTRUE) return;
    busy=false;
    if (r.generation!=generation || !count || fifo[0].report.seq!=r.seq) return;
    pending *item=fifo;
    if (r.battery) battery=r.battery;
    if (r.fix) {
#if CQV_WIFI_ENABLED
        // A Wi-Fi success says nothing about whether this modem supports GNSS.
        if (!r.radius) gnss_unsupported=r.fix_result==CQV_FIX_UNSUPPORTED;
        item->radius=r.radius;
#else
        gnss_unsupported=r.fix_result==CQV_FIX_UNSUPPORTED;
#endif
        if (gnss_unsupported) item->report.flags|=CQV_GNSS_UNSUPPORTED;
        else item->report.flags&=(uint8_t)~CQV_GNSS_UNSUPPORTED;
        if (r.fix_result==CQV_FIX_OK) {
            item->report.flags|=CQV_HAS_FIX;
            item->report.lat_e7=r.point.lat_e7;
            item->report.lng_e7=r.point.lng_e7;
            item->report.fix_utc=r.point.utc;
        }
        item->report.battery_mv=battery;
        item->wants_fix=false;
        return;
    }
    if (r.ok && (r.status==200 || r.status==204)) {
        shift();
        attempt=0;
        retry=0;
        last_ok=now;
        next_poll=now+POLL_MS;
        control(&r,now);
    } else if (r.ok && (r.status==400 || r.status==409)) {
        ESP_LOGW(tag,"Vehicle report rejected (%u)",r.status);
        shift();
    } else {
        if (attempt<5) ++attempt;
        retry=now+(1000u<<attempt);
        last_ok=0;
    }
}
void cqv_runtime_tick(uint32_t now,bool sensor_ok,bool moving) {
    if (!jobs || !results) return;
    const uint64_t ms=ms_now();
    const uint32_t own=cq4_owned()?cqv_generation():0;
    if (own!=generation) reset(own,ms);
#if CQV_WIFI_ENABLED
    serve_scan();
#endif
    harvest(ms);
    if (!generation) return;
    const uint32_t utc=utc_at(ms);
    inputs=(cqv_sample){.ms=ms,.utc=utc,.utc_valid=utc!=0,.online=last_ok && ms-last_ok<=POLL_MS*2,
        .imu_valid=sensor_ok,.moving=moving,.monitor=presence(now)};
    cqv_step(&state,&inputs);
    if (busy || ms<retry) return;
    if (!count && ms>=next_poll) {
        uint32_t added;
        (void)enqueue(CQV_STATUS,0,&added);
    }
    if (!count) return;
    pending *item=fifo;
    const bool canceled=item->report.event==CQV_LOCATE_FIX && (!state.locate || item->report.ref!=state.locate_id);
    const bool ended=item->report.event==CQV_ABNORMAL_FIX && (!state.abnormal || item->report.ref!=state.abnormal_ref);
    if ((canceled || ended) && !*item->json) { shift(); return; }
    if (!item->wants_fix && !seal(item)) return;
    io_job job={.generation=generation,.seq=item->report.seq,.fix=item->wants_fix};
    if (!job.fix) memcpy(job.json,item->json,sizeof job.json);
#if CQV_WIFI_ENABLED
    job.boot=item->report.boot;
    const uint8_t *cap=cq4_cap();
    if (cap) memcpy(job.cap,cap,sizeof job.cap);
#endif
    busy=xQueueSend(jobs,&job,0)==pdTRUE;
#if CQV_WIFI_ENABLED
    mbedtls_platform_zeroize(job.cap,sizeof job.cap);
#endif
}
#endif
