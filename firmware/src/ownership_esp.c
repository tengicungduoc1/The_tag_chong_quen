#include "ownership_esp.h"
#include <string.h>
#include "esp_bt.h"
#include "esp_log.h"
#include "mbedtls/platform_util.h"
#include "nvs.h"
#include "psa/crypto.h"
#if CQV_WIFI_ENABLED
#include "cqv_wifi_storage.h"
#endif

#define DEVICE_ALG PSA_ALG_DETERMINISTIC_ECDSA(PSA_ALG_SHA_256)
#define RECORD_KEY "owner_cfg_v1"
#define HISTORY_KEY "history_v1"
#define RESET_KEY "reset_v1"
#define DEVICE_KEY_ID ((psa_key_id_t)(CQ_VEHICLE ? 0x435156 : 0x435134))
#define IDENTITY_NS (CQ_VEHICLE ? "cqv_box" : "cq4_tag")

typedef struct {
    uint8_t digest[32], generation[4], boot[4], owner[16], cap[CQ4_CAP_SIZE], config[CQ4_CONFIG_SIZE];
} record_t;
_Static_assert(sizeof(record_t)==96,"NVS record layout");
static record_t saved;
static nvs_handle_t nvs;
static bool ready, started, legacy_waiting, history_fault;
static uint8_t public_point[65], id[8];
static uint8_t nearby[CQ4_CAP_SIZE];
typedef struct { uint8_t generation[4]; cq4_history data; } history_record;
static history_record journal;
typedef struct { uint8_t generation[4], bytes[CQV_MONITOR_SIZE]; } monitor_record;
static monitor_record monitor;
static bool monitor_fault;

static void open_monitor(void) {
    monitor=(monitor_record){0};
    monitor_fault=false;
    if (CQ_VEHICLE) return;
    size_t n=sizeof monitor;
    const esp_err_t err=nvs_get_blob(nvs,"monitor_v1",&monitor,&n);
    monitor_fault=err!=ESP_ERR_NVS_NOT_FOUND && (err!=ESP_OK || n!=sizeof monitor);
    if (monitor_fault || err!=ESP_OK || memcmp(monitor.generation,saved.generation,4)) monitor=(monitor_record){0};
}

static bool identity_error(const char *stage,int status) {
    ESP_LOGE("cq-identity","%s (%d); existing identity not replaced",stage,status);
    return false;
}
static bool radio_entropy(void) {
    return esp_bt_controller_get_status()==ESP_BT_CONTROLLER_STATUS_ENABLED && !esp_bt_controller_is_sleeping();
}
static mbedtls_svc_key_id_t key(void) { return mbedtls_svc_key_id_make(0,DEVICE_KEY_ID); }
static bool missing_key(psa_status_t rc) { return rc==PSA_ERROR_INVALID_HANDLE || rc==PSA_ERROR_DOES_NOT_EXIST; }
static bool hash(const uint8_t *src,size_t n,uint8_t out[32]) {
    size_t len=0;
    return psa_hash_compute(PSA_ALG_SHA_256,src,n,out,32,&len)==PSA_SUCCESS && len==32;
}
static psa_status_t generate_key(void) {
    psa_key_attributes_t a=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_lifetime(&a,PSA_KEY_LIFETIME_PERSISTENT);
    psa_set_key_id(&a,key());
    psa_set_key_type(&a,PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_SECP_R1));
    psa_set_key_bits(&a,256);
    psa_set_key_usage_flags(&a,PSA_KEY_USAGE_SIGN_MESSAGE);
    psa_set_key_algorithm(&a,DEVICE_ALG);
    mbedtls_svc_key_id_t result;
    return radio_entropy() ? psa_generate_key(&a,&result) : PSA_ERROR_BAD_STATE;
}
static bool sign(const uint8_t *src,size_t n,uint8_t out[CQ_SIGNATURE_SIZE]) {
    size_t len=0;
    return radio_entropy() && psa_sign_message(key(),DEVICE_ALG,src,n,out,CQ_SIGNATURE_SIZE,&len)==PSA_SUCCESS &&
           len==CQ_SIGNATURE_SIZE;
}
static bool persist_record(nvs_handle_t store,const record_t *next) {
    record_t check={0};
    size_t size=sizeof check;
    const bool ok=nvs_set_blob(store,RECORD_KEY,next,sizeof *next)==ESP_OK && nvs_commit(store)==ESP_OK &&
        nvs_get_blob(store,RECORD_KEY,&check,&size)==ESP_OK && size==sizeof check && !memcmp(&check,next,sizeof check);
    mbedtls_platform_zeroize(&check,sizeof check);
    return ok;
}
static bool save(const record_t *next) {
    const bool ok=persist_record(nvs,next);
    if (ok) saved=*next;
    else ready=false;
    return ok;
}
static bool update_id(void) {
    uint8_t bytes[36], digest[32];
    memcpy(bytes,saved.digest,32);
    memcpy(bytes+32,saved.generation,4);
    if (!hash(bytes,sizeof bytes,digest)) return false;
    memcpy(id,digest,sizeof id);
    return true;
}
// A known historical key permits a physical reset, never automatic enrollment.
static int legacy_keys(void) {
    bool found=false;
    uint8_t point[65];
    for (unsigned i=0x435132;i<=0x435133;i++) {
        size_t length=0;
        const psa_status_t rc=psa_export_public_key(mbedtls_svc_key_id_make(0,i),point,sizeof point,&length);
        if (missing_key(rc)) continue;
        if (rc!=PSA_SUCCESS || length!=sizeof point || point[0]!=4) {
            identity_error("legacy key check",rc);
            return -1;
        }
        found=true;
    }
    return found ? 1 : 0;
}
static bool unused_legacy_record(void) {
    size_t n=0;
    nvs_handle_t old;
    esp_err_t rc=nvs_open("cq_ownership",NVS_READONLY,&old);
    if (rc!=ESP_OK) return rc==ESP_ERR_NVS_NOT_FOUND || identity_error("legacy NVS open",rc);
    rc=nvs_get_blob(old,"claim3_v1",NULL,&n);
    bool ok=false;
    if (rc==ESP_ERR_NVS_NOT_FOUND) {
        uint8_t rec[sizeof(cq_owner_record)];
        n=sizeof rec;
        rc=nvs_get_blob(old,"owner_v1",rec,&n);
        // Both historical record layouts put owner state at byte 4. Allow only empty records.
        ok=rc==ESP_ERR_NVS_NOT_FOUND || (rc==ESP_OK && (n==204 || n==sizeof rec) &&
             cq4_nonzero(rec,4) && !(rec[0]&0x80) && !cq4_nonzero(rec+4,n-4));
    }
    nvs_close(old);
    return ok || identity_error("legacy record not empty or unreadable",rc);
}

static void open_history(void) {
    journal=(history_record){0};
    history_fault=false;
    size_t size=sizeof journal;
    const esp_err_t rc=nvs_get_blob(nvs,HISTORY_KEY,&journal,&size);
    if (rc==ESP_ERR_NVS_NOT_FOUND || (rc==ESP_OK && size==sizeof journal &&
        memcmp(journal.generation,saved.generation,4))) {
        journal=(history_record){0};
        memcpy(journal.generation,saved.generation,4);
        return;
    }
    history_fault=rc!=ESP_OK || size!=sizeof journal ||
        journal.data.count>CQ4_HISTORY_CAPACITY || journal.data.lost>1;
    if (history_fault) ESP_LOGE("cq-identity","History unreadable; record retained");
}

static bool start_identity(bool recovery) {
    if (started) return ready;
    if (!radio_entropy()) return identity_error("radio entropy unavailable",0);
    started=true;
    psa_status_t status=psa_crypto_init();
    if (status!=PSA_SUCCESS) return identity_error("PSA init",status);
    record_t next={0};
    size_t n=sizeof next, public_len=0;
    nvs_handle_t inspected;
    esp_err_t rc=nvs_open(IDENTITY_NS,NVS_READONLY,&inspected);
    if (rc==ESP_OK) {
        rc=nvs_get_blob(inspected,RECORD_KEY,&next,&n);
        size_t history_size=0;
        if (rc==ESP_ERR_NVS_NOT_FOUND &&
            nvs_get_blob(inspected,HISTORY_KEY,NULL,&history_size)!=ESP_ERR_NVS_NOT_FOUND) {
            nvs_close(inspected);
            return identity_error("History exists without ownership record",0);
        }
        nvs_close(inspected);
    }
    if (rc!=ESP_OK && rc!=ESP_ERR_NVS_NOT_FOUND) return identity_error("Read CQ4 storage",rc);
    psa_status_t found=psa_export_public_key(key(),public_point,sizeof public_point,&public_len);
    const bool fresh=rc==ESP_ERR_NVS_NOT_FOUND;
    if (recovery && !fresh) return identity_error("CQ4 record already present",rc);
    if (fresh) {
        if (!missing_key(found)) return identity_error("CQ4 key without record or key check failed",found);
        const int legacy=CQ_VEHICLE ? 0 : legacy_keys();
        if (legacy<0 || (recovery && !legacy)) return false;
        if (legacy && !recovery) {
            legacy_waiting=true;
            return identity_error("legacy key present",0);
        }
        if (!CQ_VEHICLE && !legacy && !unused_legacy_record()) return false;
        next.generation[3]=1;
    } else if (n!=sizeof next) return identity_error("read CQ4 record",rc);
    if (!cq4_nonzero(next.generation,4) || (next.generation[0]&0x80)) return identity_error("invalid CQ4 generation",0);
    const bool pending=!cq4_nonzero(next.digest,sizeof next.digest);
    const bool owned=cq4_nonzero(next.owner,sizeof next.owner);
    const bool configured=cq4_nonzero(next.config,sizeof next.config);
    uint32_t boot=cq4_le32(next.boot);
    if (owned!=cq4_nonzero(next.cap,sizeof next.cap) || (configured &&
        (!owned || cq4_config_decide((uint8_t[CQ4_CONFIG_SIZE]){0},next.config)!=1))) return identity_error("invalid owner/configuration record",0);
    if (pending && (boot || owned || next.generation[0] || next.generation[1] || next.generation[2] || next.generation[3]!=1))
        return identity_error("inconsistent pending record",0);
    if (!pending && !boot) return identity_error("missing boot counter",0);
    rc=nvs_open(IDENTITY_NS,NVS_READWRITE,&nvs);
    if (rc!=ESP_OK) return identity_error("CQ4 NVS open",rc);
    // Write the pending record before creating a new key so a reboot can resume.
    if (fresh && !save(&next)) return identity_error("initialize CQ4 record",0);
    if (pending && missing_key(found)) {
        status=generate_key();
        if (status!=PSA_SUCCESS) return identity_error("generate persistent key",status);
        found=psa_export_public_key(key(),public_point,sizeof public_point,&public_len);
    }
    if (found!=PSA_SUCCESS) return identity_error("read CQ4 public key",found);
    uint8_t digest[32];
    if (public_len!=sizeof public_point || public_point[0]!=4 ||
        !hash(public_point,sizeof public_point,digest) || (!pending && memcmp(digest,next.digest,32)) || boot==UINT32_MAX)
        return identity_error("invalid CQ4 public key or record binding",0);
    memcpy(next.digest,digest,sizeof digest);
    cq4_put32(next.boot,boot+1);
    const bool ok=save(&next) && update_id();
    mbedtls_platform_zeroize(&next,sizeof next);
    if (ok) { open_history(); open_monitor(); }
    return ready=ok || identity_error("persist boot or compute ID",0);
}

bool cq4_identity_start(void) { return start_identity(false); }
bool cq4_legacy_waiting(void) { return legacy_waiting; }
bool cq4_recover_legacy(void) {
    if (!legacy_waiting || ready || !radio_entropy()) return false;
    started=legacy_waiting=false;
    return start_identity(true);
}
bool cq4_ready(void) { return ready; }
bool cq4_owned(void) { return ready && cq4_nonzero(saved.owner,sizeof saved.owner); }
const uint8_t *cq4_cap(void) { return cq4_owned() ? saved.cap : NULL; }
const uint8_t *cq4_nearby_cap(void) {
    if (!cq4_owned()) return NULL;
    if (cq4_nonzero(nearby,sizeof nearby)) return nearby;
    static const uint8_t domain[]="cq4-nearby-v1";
    const psa_algorithm_t alg=PSA_ALG_HMAC(PSA_ALG_SHA_256);
    psa_key_attributes_t attrs=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attrs,PSA_KEY_TYPE_HMAC);
    psa_set_key_bits(&attrs,128);
    psa_set_key_usage_flags(&attrs,PSA_KEY_USAGE_SIGN_MESSAGE);
    psa_set_key_algorithm(&attrs,alg);
    mbedtls_svc_key_id_t ephemeral;
    if (psa_import_key(&attrs,saved.cap,sizeof saved.cap,&ephemeral)!=PSA_SUCCESS) return NULL;
    uint8_t mac[32];
    size_t length=0;
    const bool ok=psa_mac_compute(ephemeral,alg,domain,sizeof domain-1,mac,sizeof mac,&length)==PSA_SUCCESS &&
        length==sizeof mac && cq4_nonzero(mac,sizeof nearby) && memcmp(mac,saved.cap,sizeof nearby)!=0;
    (void)psa_destroy_key(ephemeral);
    if (ok) memcpy(nearby,mac,sizeof nearby);
    mbedtls_platform_zeroize(mac,sizeof mac);
    return ok ? nearby : NULL;
}
const uint8_t *cq4_config(void) { return saved.config; }
uint32_t cq4_boot(void) { return cq4_le32(saved.boot); }
void cq4_ble_address(uint8_t out[6]) {
    // Public ID already includes the ownership generation, not the boot counter.
    memcpy(out,id,6);
    out[5]=(out[5]&0x3f)|0xc0;
    if (!memcmp(out,(uint8_t[]){0,0,0,0,0,0xc0},6) ||
        !memcmp(out,(uint8_t[]){0xff,0xff,0xff,0xff,0xff,0xff},6)) out[0]^=1;
}
void cq4_label(char name[20]) {
    static const char hex[]="0123456789ABCDEF";
    memcpy(name,"CQ-",3);
    for (unsigned i=0;i<sizeof id;i++) { name[3+2*i]=hex[id[i]>>4]; name[4+2*i]=hex[id[i]&15]; }
    name[19]='\0';
}
void cq4_discovery(uint8_t mfg[11]) {
    mfg[0]=mfg[1]=0xff;
    mfg[2]=(CQ_VEHICLE ? 0x42 : 0x40)+(cq4_owned() ? 1 : 0);
    memcpy(mfg+3,id,sizeof id);
}
void cq4_hint(uint8_t out[69]) {
    memcpy(out,public_point,sizeof public_point);
    memcpy(out+sizeof public_point,saved.generation,4);
}
static bool permitted_owner(const uint8_t *owner) {
    return cq4_nonzero(owner,sizeof saved.owner) && (!cq4_owned() || !memcmp(owner,saved.owner,sizeof saved.owner));
}
static bool commit_proof(uint8_t proof[CQ3_PROOF_SIZE]) {
    if (!ready || !permitted_owner(proof+40)) return false;
    record_t next=saved;
    const bool first=!cq4_owned();
    bool ok=!first;
    if (first) {
        memcpy(next.owner,proof+40,sizeof next.owner);
        ok=radio_entropy() && psa_generate_random(next.cap,sizeof next.cap)==PSA_SUCCESS &&
            cq4_nonzero(next.cap,sizeof next.cap);
    }
    static const uint8_t domain[]="cq-vehicle-v1";
    uint8_t message[CQ3_BODY_SIZE+CQ4_CAP_SIZE+(CQ_VEHICLE ? sizeof domain-1 : 0)];
    memcpy(message,proof,CQ3_BODY_SIZE);
    memcpy(message+CQ3_BODY_SIZE,next.cap,sizeof next.cap);
    if (CQ_VEHICLE) memcpy(message+CQ3_BODY_SIZE+CQ4_CAP_SIZE,domain,sizeof domain-1);
    ok=ok && sign(message,sizeof message,proof+CQ3_BODY_SIZE) && (!first || save(&next));
    if (ok) memcpy(proof+CQ3_CAP_AT,next.cap,sizeof next.cap);
    mbedtls_platform_zeroize(message,sizeof message);
    mbedtls_platform_zeroize(&next,sizeof next);
    return ok;
}
void cq4_claim_sample(cq_claim3 *claim,uint32_t now,bool down) {
    if (claim->status!=CQ_CLAIM_WAITING || claim->received!=CQ3_BODY_SIZE) return;
    if (!ready || !permitted_owner(claim->data+40)) { claim->status=CQ_CLAIM_REJECTED; return; }
    cq3_sample(claim,now,down,saved.digest,saved.generation,commit_proof);
}
static uint32_t record_generation(const record_t *record) {
    const uint8_t *g=record->generation;
    return (uint32_t)g[0]<<24 | (uint32_t)g[1]<<16 | (uint32_t)g[2]<<8 | g[3];
}

bool cq4_reset(void) {
    if (!ready) return false;
    const uint32_t target=record_generation(&saved)+1;
    uint32_t check=0;
    return target>1 && target<=0x7fffffff &&
        nvs_set_u32(nvs,RESET_KEY,target)==ESP_OK && nvs_commit(nvs)==ESP_OK &&
        nvs_get_u32(nvs,RESET_KEY,&check)==ESP_OK && check==target;
}

static bool clear_bonds(void) {
    // Only on physical-reset recovery, before NimBLE loads the namespace.
    nvs_handle_t store;
    if (nvs_open("nimble_bond",NVS_READWRITE,&store)!=ESP_OK) return false;
    const bool ok=nvs_erase_all(store)==ESP_OK && nvs_commit(store)==ESP_OK;
    nvs_close(store);
    return ok;
}

bool cq4_resume_reset(void) {
    nvs_handle_t store;
    esp_err_t rc=nvs_open(IDENTITY_NS,NVS_READONLY,&store);
    if (rc!=ESP_OK) return rc==ESP_ERR_NVS_NOT_FOUND;
    uint32_t target=0;
    rc=nvs_get_u32(store,RESET_KEY,&target);
    nvs_close(store);
    if (rc!=ESP_OK) return rc==ESP_ERR_NVS_NOT_FOUND;
    if (target<=1 || target>0x7fffffff || nvs_open(IDENTITY_NS,NVS_READWRITE,&store)!=ESP_OK) return false;

    record_t record={0};
    size_t n=sizeof record;
    bool ok=nvs_get_blob(store,RECORD_KEY,&record,&n)==ESP_OK && n==sizeof record &&
        cq4_nonzero(record.digest,sizeof record.digest) && cq4_nonzero(record.boot,sizeof record.boot);
    if (ok && record_generation(&record)==target-1) {
        memset(record.owner,0,sizeof record.owner);
        memset(record.cap,0,sizeof record.cap);
        memset(record.config,0,sizeof record.config);
        for (unsigned i=0;i<4;i++) record.generation[i]=(uint8_t)(target>>(24-8*i));
        // Never expose new generation until old keys are gone; a power cut leaves intent to resume.
        ok=clear_bonds();
#if CQV_WIFI_ENABLED
        if (ok) {
            const esp_err_t err=nvs_erase_key(store,CQV_WIFI_RECORD_KEY);
            ok=(err==ESP_OK || err==ESP_ERR_NVS_NOT_FOUND) && nvs_commit(store)==ESP_OK;
        }
#endif
        ok=ok && persist_record(store,&record);
    } else if (ok) {
        ok=record_generation(&record)==target && !cq4_nonzero(record.owner,sizeof record.owner) &&
           !cq4_nonzero(record.cap,sizeof record.cap) && !cq4_nonzero(record.config,sizeof record.config);
    }
    if (ok) ok=nvs_erase_key(store,RESET_KEY)==ESP_OK && nvs_commit(store)==ESP_OK;
    mbedtls_platform_zeroize(&record,sizeof record);
    nvs_close(store);
    return ok;
}
bool cq4_save_config(const uint8_t config[CQ4_CONFIG_SIZE],uint8_t ack[CQ4_ACK_SIZE]) {
    static const uint8_t domain[]="cq4-ack-v1";
    if (!cq4_owned()) return false;
    const int decision=cq4_config_decide(saved.config,config);
    if (decision<0) return false;
    if (decision>0) {
        record_t next=saved;
        memcpy(next.config,config,sizeof next.config);
        const bool ok=save(&next);
        mbedtls_platform_zeroize(&next,sizeof next);
        if (!ok) return false;
    }
    uint8_t message[sizeof domain-1+CQ4_CAP_SIZE+CQ4_CONFIG_SIZE];
    memcpy(message,domain,sizeof domain-1);
    memcpy(message+sizeof domain-1,saved.cap,sizeof saved.cap);
    memcpy(message+sizeof domain-1+sizeof saved.cap,saved.config,sizeof saved.config);
    memcpy(ack,saved.config,4);
    const bool ok=sign(message,sizeof message,ack+4);
    mbedtls_platform_zeroize(message,sizeof message);
    return ok;
}

const uint8_t *cqv_monitor_key(void) {
    return !CQ_VEHICLE && cq4_owned() && !monitor_fault && cq4_le32(monitor.bytes) &&
        cq4_nonzero(monitor.bytes+4,16) ? monitor.bytes+4 : NULL;
}
bool cqv_monitor_save(const uint8_t config[CQV_MONITOR_SIZE],uint8_t ack[CQ4_ACK_SIZE]) {
    if (CQ_VEHICLE || !cq4_owned() || monitor_fault) return false;
    const uint32_t v=cq4_le32(config), saved_v=cq4_le32(monitor.bytes);
    if (!v || v<saved_v || (v==saved_v && memcmp(config,monitor.bytes,CQV_MONITOR_SIZE))) return false;
    if (v>saved_v) {
        monitor_record next,check;
        memcpy(next.generation,saved.generation,4);
        memcpy(next.bytes,config,sizeof next.bytes);
        size_t n=sizeof check;
        const bool ok=nvs_set_blob(nvs,"monitor_v1",&next,sizeof next)==ESP_OK && nvs_commit(nvs)==ESP_OK &&
            nvs_get_blob(nvs,"monitor_v1",&check,&n)==ESP_OK && n==sizeof check && !memcmp(&next,&check,n);
        if (ok) monitor=next;
        mbedtls_platform_zeroize(&next,sizeof next);
        mbedtls_platform_zeroize(&check,sizeof check);
        if (!ok) { monitor_fault=true; return false; }
    }
    static const uint8_t domain[]="cq-monitor-v1";
    uint8_t msg[sizeof domain-1+CQ4_CAP_SIZE+CQV_MONITOR_SIZE];
    memcpy(msg,domain,sizeof domain-1);
    memcpy(msg+sizeof domain-1,saved.cap,CQ4_CAP_SIZE);
    memcpy(msg+sizeof domain-1+CQ4_CAP_SIZE,monitor.bytes,CQV_MONITOR_SIZE);
    memcpy(ack,monitor.bytes,4);
    const bool ok=sign(msg,sizeof msg,ack+4);
    mbedtls_platform_zeroize(msg,sizeof msg);
    return ok;
}
uint32_t cqv_generation(void) {
    return ((uint32_t)saved.generation[0]<<24)|((uint32_t)saved.generation[1]<<16)|
        ((uint32_t)saved.generation[2]<<8)|saved.generation[3];
}
bool cqv_report_seal(const uint8_t *report,size_t n,uint8_t digest[32],uint8_t signature[64]) {
    if (!CQ_VEHICLE || !cq4_owned() || n<16 || memcmp(report+4,saved.generation,4)) return false;
    bool valid=n==40 && !memcmp(report,"CQT1",4);
#if CQV_WIFI_ENABLED
    valid|=(n==42 && !memcmp(report,"CQT2",4)) ||
        (n>=30 && n<=72 && (n-16)%7==0 && !memcmp(report,"CQW1",4));
#endif
    if (!valid) return false;
    memcpy(digest,saved.digest,32);
    return sign(report,n,signature);
}

static bool save_history(const history_record *next) {
    history_record check;
    size_t n=sizeof check;
    if (nvs_set_blob(nvs,HISTORY_KEY,next,sizeof *next)!=ESP_OK || nvs_commit(nvs)!=ESP_OK ||
        nvs_get_blob(nvs,HISTORY_KEY,&check,&n)!=ESP_OK || n!=sizeof check || memcmp(&check,next,n)) {
        history_fault=true;
        ESP_LOGE("cq-identity","History commit unconfirmed; journal suspended");
        return false;
    }
    journal=*next;
    return true;
}

void cq4_record_window(uint32_t now,uint16_t self,uint16_t members,
                       uint16_t previous_missing,uint16_t missing) {
    if (!cq4_owned() || history_fault || previous_missing==missing) return;
    uint32_t generation=0;
    for (unsigned i=0;i<4;++i) generation=(generation<<8)|saved.generation[i];
    const cq4_history_event event={.generation=generation,.boot=cq4_boot(),
        .version=cq4_le32(saved.config),.uptime_ms=now,.self=self,.members=members,
        .previous_missing=previous_missing,.missing=missing,.eligible=true};
    history_record next;
    memcpy(next.generation,saved.generation,4);
    if (cq4_history_append(&journal.data,&next.data,&event,sign)) (void)save_history(&next);
    else if (!journal.data.lost) {
        next=journal;
        next.data.lost=1;
        (void)save_history(&next);
    }
}

size_t cq4_read_history(uint8_t out[CQ4_HISTORY_REPLY_SIZE]) {
    if (!cq4_owned() || history_fault) return 0;
    memset(out,0,CQ4_HISTORY_REPLY_SIZE);
    const size_t n=cq4_history_read(&journal.data,out+1);
    if (!n) return 0;
    out[0]=(n==CQ4_HISTORY_RECORD_SIZE ? 1 : 0) | (journal.data.lost ? 2 : 0);
    if (n!=CQ4_HISTORY_RECORD_SIZE) out[1]=0;
    return CQ4_HISTORY_REPLY_SIZE;
}

bool cq4_commit_history_ack(const uint8_t cursor[CQ4_HISTORY_ID_SIZE]) {
    if (!cq4_owned() || history_fault) return false;
    history_record next;
    memcpy(next.generation,saved.generation,4);
    const cq4_history_ack_result action=cq4_history_ack(&journal.data,&next.data,cursor,CQ4_HISTORY_ID_SIZE);
    return action==CQ4_HISTORY_ACK_REPEAT || (action==CQ4_HISTORY_ACK_POP && save_history(&next));
}
