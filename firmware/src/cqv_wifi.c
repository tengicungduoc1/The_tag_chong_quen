#include "cqv_wifi.h"
#include "cqv_wifi_storage.h"
#include "cq4.h"
#include "esp_crt_bundle.h"
#include "esp_event.h"
#include "esp_http_client.h"
#include "esp_netif_sntp.h"
#include "esp_wifi_default.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/task.h"
#include "mbedtls/platform_util.h"
#include "nvs.h"
#include "psa/crypto.h"
#include <string.h>
#include <time.h>

enum { SCANNED=1, GOT_IP=2, LEFT=4, SCAN_MS=3600, JOIN_MS=4500, HTTP_MS=8000, RETRY_MS=60000 };
static EventGroupHandle_t events;
static bool initialized, on;
static uint32_t rf_epoch, config_epoch, owner_generation, last_owner, last_config;
static uint8_t owner_cap[16];
static uint64_t backoff_until;
static uint8_t nonce[12];
static bool nonce_ready;
static uint32_t nonce_at;

uint32_t cqv_wifi_rf_stamp(void) { return __atomic_load_n(&rf_epoch,__ATOMIC_ACQUIRE); }
static uint64_t now_ms(void) { return (uint64_t)esp_timer_get_time()/1000; }
static void rf_edge(void) { (void)__atomic_add_fetch(&rf_epoch,1,__ATOMIC_RELEASE); }

static void event(void *arg,esp_event_base_t base,int32_t id,void *data) {
    (void)arg; (void)data;
    if (base==WIFI_EVENT && id==WIFI_EVENT_SCAN_DONE) xEventGroupSetBits(events,SCANNED);
    else if (base==IP_EVENT && id==IP_EVENT_STA_GOT_IP) {
        xEventGroupClearBits(events,LEFT);
        xEventGroupSetBits(events,GOT_IP);
    } else if ((base==WIFI_EVENT && id==WIFI_EVENT_STA_DISCONNECTED) ||
               (base==IP_EVENT && id==IP_EVENT_STA_LOST_IP)) {
        xEventGroupClearBits(events,GOT_IP);
        xEventGroupSetBits(events,LEFT);
    }
}

static bool start(void) {
    if (on) return true;
    if (!initialized) {
        // A partial SDK initialization fails closed for this boot; BLE and LTE remain available.
        if (events) return false;
        events=xEventGroupCreate();
        if (!events || esp_netif_init()!=ESP_OK || esp_event_loop_create_default()!=ESP_OK) return false;
        const esp_netif_config_t net=ESP_NETIF_DEFAULT_WIFI_STA();
        esp_netif_t *sta=esp_netif_new(&net);
        if (!sta || esp_netif_attach_wifi_station(sta)!=ESP_OK || esp_wifi_set_default_wifi_sta_handlers()!=ESP_OK) return false;
        wifi_init_config_t init=WIFI_INIT_CONFIG_DEFAULT();
        init.nvs_enable=0;
        if (esp_wifi_init(&init)!=ESP_OK || esp_wifi_set_storage(WIFI_STORAGE_RAM)!=ESP_OK ||
            esp_wifi_set_mode(WIFI_MODE_STA)!=ESP_OK ||
            esp_event_handler_register(WIFI_EVENT,ESP_EVENT_ANY_ID,event,NULL)!=ESP_OK ||
            esp_event_handler_register(IP_EVENT,ESP_EVENT_ANY_ID,event,NULL)!=ESP_OK) return false;
        initialized=true;
    }
    xEventGroupClearBits(events,SCANNED|GOT_IP|LEFT);
    rf_edge();
    on=esp_wifi_start()==ESP_OK;
    if (!on) rf_edge();
    return on;
}

void cqv_wifi_idle(void) {
    if (!on) return;
    (void)esp_wifi_disconnect();
    wifi_config_t blank={0};
    (void)esp_wifi_set_config(WIFI_IF_STA,&blank);
    // If stop fails, keep absence detection inhibited until a confirmed stop.
    if (esp_wifi_stop()==ESP_OK) { on=false; rf_edge(); }
}

size_t cqv_wifi_scan(cqv_ap aps[CQV_WIFI_AP_LIMIT]) {
    if (!start()) return 0;
    xEventGroupClearBits(events,SCANNED);
    const wifi_scan_config_t scan={.scan_type=WIFI_SCAN_TYPE_PASSIVE,.scan_time.passive=120};
    size_t n=0;
    if (esp_wifi_scan_start(&scan,false)==ESP_OK) {
        if (xEventGroupWaitBits(events,SCANNED,pdTRUE,pdFALSE,pdMS_TO_TICKS(SCAN_MS))&SCANNED) {
            wifi_ap_record_t record;
            while (n<CQV_WIFI_AP_LIMIT && esp_wifi_scan_get_ap_record(&record)==ESP_OK) {
                if ((record.bssid[0]&3) || !cq4_nonzero(record.bssid,6) || record.rssi < -127 || record.rssi > -10) continue;
                bool duplicate=false;
                for (size_t i=0;i<n;i++) if (!memcmp(aps[i].bssid,record.bssid,6)) duplicate=true;
                if (duplicate) continue;
                memcpy(aps[n].bssid,record.bssid,6);
                aps[n++].rssi=record.rssi;
            }
        } else (void)esp_wifi_scan_stop();
    }
    (void)esp_wifi_clear_ap_list();
    return n;
}

void cqv_wifi_owner(uint32_t gen,const uint8_t cap[16]) {
    owner_generation=gen;
    mbedtls_platform_zeroize(owner_cap,sizeof owner_cap);
    if (cap) memcpy(owner_cap,cap,sizeof owner_cap);
}

static bool load(uint8_t plain[CQV_WIFI_PLAIN]) {
    cqv_wifi_saved saved;
    size_t n=sizeof saved;
    nvs_handle_t store;
    if (!owner_generation || nvs_open("cqv_box",NVS_READONLY,&store)!=ESP_OK) return false;
    const bool ok=nvs_get_blob(store,CQV_WIFI_RECORD_KEY,&saved,&n)==ESP_OK && n==sizeof saved &&
        saved.generation==owner_generation && cqv_wifi_open(&saved,owner_cap,plain);
    nvs_close(store);
    return ok;
}

static bool connect_saved(void) {
    uint8_t plain[CQV_WIFI_PLAIN]={0};
    wifi_config_t config={.sta={.threshold.authmode=WIFI_AUTH_WPA2_PSK,.pmf_cfg.capable=true,
        .sae_pwe_h2e=WPA3_SAE_PWE_BOTH}};
    const bool have=load(plain) && plain[0];
    if (have) {
        memcpy(config.sta.ssid,plain+2,plain[0]);
        memcpy(config.sta.password,plain+34,plain[1]);
    }
    mbedtls_platform_zeroize(plain,sizeof plain);
    bool ok=have && start();
    if (ok) {
        xEventGroupClearBits(events,GOT_IP|LEFT);
        ok=esp_wifi_set_config(WIFI_IF_STA,&config)==ESP_OK && esp_wifi_connect()==ESP_OK;
    }
    mbedtls_platform_zeroize(&config,sizeof config);
    if (!ok) return false;
    const EventBits_t bits=xEventGroupWaitBits(events,GOT_IP|LEFT,pdFALSE,pdFALSE,pdMS_TO_TICKS(JOIN_MS));
    if (!(bits&GOT_IP) || (bits&LEFT)) return false;
    if (time(NULL)>=1704067200) return true;
    esp_sntp_config_t clock=ESP_NETIF_SNTP_DEFAULT_CONFIG("time.cloudflare.com");
    if (esp_netif_sntp_init(&clock)!=ESP_OK) return false;
    const bool synced=esp_netif_sntp_sync_wait(pdMS_TO_TICKS(2300))==ESP_OK && time(NULL)>=1704067200;
    esp_netif_sntp_deinit();
    return synced;
}

typedef struct { char *text; size_t n; bool invalid; } reply;
static esp_err_t receive(esp_http_client_event_t *e) {
    if (e->event_id!=HTTP_EVENT_ON_DATA) return ESP_OK;
    if (esp_http_client_get_status_code(e->client)!=200) return ESP_OK;
    reply *r=e->user_data;
    if (e->data_len<0 || (size_t)e->data_len>=CQV_MODEM_REPLY_MAX-r->n) {
        r->invalid=true;
        return ESP_FAIL;
    }
    const unsigned char *bytes=e->data;
    for (int i=0;i<e->data_len;i++) if (bytes[i]<33 || bytes[i]>126) { r->invalid=true; return ESP_FAIL; }
    memcpy(r->text+r->n,e->data,(size_t)e->data_len);
    r->n+=(size_t)e->data_len;
    r->text[r->n]=0;
    return ESP_OK;
}

bool cqv_wifi_post(const char *json,char out[CQV_MODEM_REPLY_MAX],unsigned *status) {
    const char *url=cqv_modem_endpoint();
    const uint32_t settings=__atomic_load_n(&config_epoch,__ATOMIC_ACQUIRE);
    if (owner_generation!=last_owner || settings!=last_config) {
        last_owner=owner_generation;
        last_config=settings;
        backoff_until=0;
    }
    bool ok=false;
    *status=0;
    *out=0;
    if (!url || now_ms()<backoff_until) { cqv_wifi_idle(); return false; }
    if (connect_saved()) {
        reply r={.text=out};
        const esp_http_client_config_t config={.url=url,.method=HTTP_METHOD_POST,.timeout_ms=3500,
            .disable_auto_redirect=true,.max_authorization_retries=-1,.transport_type=HTTP_TRANSPORT_OVER_SSL,
            .crt_bundle_attach=esp_crt_bundle_attach,.tls_version=ESP_HTTP_CLIENT_TLS_VER_TLS_1_2,
            .is_async=true,.event_handler=receive,.user_data=&r,.buffer_size=768,.buffer_size_tx=768};
        esp_http_client_handle_t client=esp_http_client_init(&config);
        if (client) {
            if (esp_http_client_set_header(client,"Content-Type","application/json")==ESP_OK &&
                esp_http_client_set_post_field(client,json,(int)strlen(json))==ESP_OK) {
                const uint64_t until=now_ms()+HTTP_MS;
                esp_err_t rc;
                do {
                    rc=esp_http_client_perform(client);
                    if (rc!=ESP_ERR_HTTP_EAGAIN) break;
                    vTaskDelay(1);
                } while (now_ms()<until && !(xEventGroupGetBits(events)&LEFT));
                const int code=esp_http_client_get_status_code(client);
                ok=rc==ESP_OK && !r.invalid && code>=100 && code<=599 &&
                    (code!=200 || (r.n && esp_http_client_is_complete_data_received(client)));
                if (ok) *status=(unsigned)code;
            }
            (void)esp_http_client_cleanup(client);
        }
    }
    cqv_wifi_idle();
    if (!ok || *status>=500 || (*status>=300 && *status<400)) backoff_until=now_ms()+RETRY_MS;
    return ok;
}

void cqv_wifi_cancel(void) {
    nonce_ready=false;
    mbedtls_platform_zeroize(nonce,sizeof nonce);
}

static bool persist(const cqv_wifi_saved *value,bool clear) {
    nvs_handle_t store;
    if (nvs_open("cqv_box",NVS_READWRITE,&store)!=ESP_OK) return false;
    const esp_err_t rc=clear ? nvs_erase_key(store,CQV_WIFI_RECORD_KEY) :
        nvs_set_blob(store,CQV_WIFI_RECORD_KEY,value,sizeof *value);
    cqv_wifi_saved check;
    size_t n=sizeof check;
    bool ok=false;
    if ((rc==ESP_OK || (clear && rc==ESP_ERR_NVS_NOT_FOUND)) && nvs_commit(store)==ESP_OK) {
        const esp_err_t get=nvs_get_blob(store,CQV_WIFI_RECORD_KEY,&check,&n);
        ok=clear ? get==ESP_ERR_NVS_NOT_FOUND : get==ESP_OK && n==sizeof check && !memcmp(&check,value,n);
    }
    nvs_close(store);
    return ok;
}

size_t cqv_wifi_configure(uint8_t command,const uint8_t *input,uint8_t *out,uint32_t now,
    uint32_t generation,const uint8_t cap[16]) {
    if (!generation || !cap) return 0;
    if (command==CQV_WIFI_BEGIN) {
        cqv_wifi_cancel();
        if (!cq4_nonzero(input,12) || psa_generate_random(nonce,sizeof nonce)!=PSA_SUCCESS ||
            !cq4_nonzero(nonce,sizeof nonce) || !cqv_wifi_challenge(cap,input,nonce,out+12)) return 0;
        memcpy(out,nonce,sizeof nonce);
        nonce_at=now;
        nonce_ready=true;
        return 28;
    }
    if (command!=CQV_WIFI_SET || !nonce_ready || now-nonce_at>=10000) { cqv_wifi_cancel(); return 0; }
    _Static_assert(CQV_WIFI_SET_SIZE==CQV_WIFI_PLAIN+CQV_WIFI_TAG,"Wi-Fi envelope size");
    cqv_wifi_saved saved={.generation=generation};
    memcpy(saved.sealed,nonce,sizeof nonce);
    memcpy(saved.sealed+sizeof nonce,input,CQV_WIFI_SET_SIZE);
    cqv_wifi_cancel(); // One attempt per challenge, including failed authentication.
    uint8_t plain[CQV_WIFI_PLAIN];
    const bool valid=cqv_wifi_open(&saved,cap,plain);
    const bool clear=valid && !plain[0];
    mbedtls_platform_zeroize(plain,sizeof plain);
    if (!valid || !cqv_wifi_ack(cap,saved.sealed,input+CQV_WIFI_PLAIN,out) || !persist(&saved,clear)) return 0;
    (void)__atomic_add_fetch(&config_epoch,1,__ATOMIC_RELEASE);
    return 16;
}
