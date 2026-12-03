#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "confirm.h"
#include "group.h"
#include "motion.h"
#include "ownership_esp.h"
#include "cqv_runtime.h"
#if CQV_WIFI_ENABLED
#include "cqv_wifi.h"
static uint32_t scan_wifi_stamp;
#endif
#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "driver/ledc.h"
#include "esp_bt.h"
#include "esp_log.h"
#include "esp_pm.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "mbedtls/platform_util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "psa/crypto.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include "store/config/ble_store_config.h"

void ble_store_config_init(void); // ESP-IDF NimBLE store initializer (as in bleprph).

#define BUTTON GPIO_NUM_3
#define LED GPIO_NUM_4
#define BUZZER GPIO_NUM_1
#define SDA GPIO_NUM_5
#define SCL GPIO_NUM_6
#define UUID_AT(n) BLE_UUID128_INIT(0xac,0x3b,0x19,0xad,0xe8,0x88,0x0c,0x82,0x15,0x42,0xb7,0x14,n,0x00,0x1c,0x5b)
#define RADIO_MAC PSA_ALG_TRUNCATED_MAC(PSA_ALG_HMAC(PSA_ALG_SHA_256),8)
enum { TICK_MS=20, SCAN_MS=900, IDLE_GAP_MS=1100, ADV_FRAME_MS=260,
       RECENT_MS=4200, MOVE_MS=7000, RING_MS=5000, PEER_MUTE_MS=2500 };
static const char *TAG="cq-ordinary";
static const ble_uuid128_t ordinary_uuid=UUID_AT(1), claim_uuid=UUID_AT(5), ops_uuid=UUID_AT(6);
static const struct ble_hs_adv_fields primary_adv={
    .flags=BLE_HS_ADV_F_DISC_GEN|BLE_HS_ADV_F_BREDR_UNSUP,
    .uuids128=&ordinary_uuid,.num_uuids128=1,.uuids128_is_complete=1,
};
static uint32_t sensor_snapshot; // Timestamp with two low bits reserved for valid/moving.
static uint32_t now_ms(void) { return (uint32_t)(esp_timer_get_time()/1000); }
static bool due(uint32_t now,uint32_t at) { return (int32_t)(now-at)>=0; }

// All state below is owned by the NimBLE host event queue (including button and buzzer).
static struct ble_npl_callout timer;
static uint16_t conn=BLE_HS_CONN_HANDLE_NONE;
static bool disconnecting, address_set, rediscover, scan_running, refresh_by_restart;
static bool bond_ok, bond_fault;
static bool buzzer_ok, sounding, find_ring, imu_ok, moving, observed;
static uint32_t connected_at, activity_at, ring_at, motion_at, observed_at;
static uint32_t advertise_at, refresh_at, scan_at, scan_started, seq, episode, terminate_at;
static uint32_t monitor_seq, monitor_slot;
static uint16_t heard, seen, mute_hint;
static uint32_t mute_at;
static bool fast_scan, rf_busy, scan_interrupted;
static int adv_fault, scan_fault, tx_fault;
static int tx_applied=-1;
static cq_button button;
static cq_claim3 claim;
static cq4_ops ops;
static cq_group group;
static cq4_peer peers[16];
static uint64_t closed[16];
static uint32_t peer_at[16];
static mbedtls_svc_key_id_t radio_key;
static uint8_t config[CQ4_CONFIG_SIZE];
static bool tx_power(void);

static bool linked(void) { return conn!=BLE_HS_CONN_HANDLE_NONE; }
static bool grouped(void) { return group.members && (group.members & (group.members-1)) &&
                                  !mbedtls_svc_key_id_is_null(radio_key); }
static void sensor_view(uint32_t now) {
    const uint32_t s=__atomic_load_n(&sensor_snapshot,__ATOMIC_RELAXED);
    imu_ok=(s&1) && (now&~3u)-(s&~3u)<=CQ_MOTION_GAP_MS;
    if (!imu_ok) moving=false;
    else if (s&2) { moving=true; motion_at=s&~3u; }
    else if (moving && now-motion_at>=MOVE_MS) moving=false;
}
static bool alerting(uint32_t now) {
    return cq4_ready() && buzzer_ok && imu_ok && observed && now-observed_at<RECENT_MS && cq_ring(&group);
}
static bool drive(bool on) {
    if (!buzzer_ok) return false;
    esp_err_t rc;
    if (on) {
        // Only the NimBLE host changes duty at runtime; no fade or software PWM.
        rc=ledc_set_duty(LEDC_LOW_SPEED_MODE,LEDC_CHANNEL_0,512);
        if (rc==ESP_OK) rc=ledc_update_duty(LEDC_LOW_SPEED_MODE,LEDC_CHANNEL_0);
    } else rc=ledc_stop(LEDC_LOW_SPEED_MODE,LEDC_CHANNEL_0,0);
    if (rc!=ESP_OK) {
        (void)ledc_stop(LEDC_LOW_SPEED_MODE,LEDC_CHANNEL_0,0);
        buzzer_ok=sounding=false;
        ESP_LOGE(TAG,"Buzzer PWM failed: %s",esp_err_to_name(rc));
        return false;
    }
    sounding=on;
    return true;
}
static void audio(uint32_t now) {
    if (find_ring && now-ring_at>=RING_MS) find_ring=false;
    const bool on=cq4_ready() && (find_ring || (alerting(now) && now%620<155));
    if (on!=sounding) (void)drive(on);
}
static void invalid_window(void) {
    seen=0;
    cq_window_peers(&group,0,0,false,0,NULL);
}
static void drop_scan(void) {
    if (!scan_running) return;
    scan_running=false;
    seen=0;
    (void)ble_gap_disc_cancel();
}
static bool load_group_key(void) {
    if (!group.members || !(group.members&(group.members-1)) || grouped()) return true;
    psa_key_attributes_t attrs=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attrs,PSA_KEY_TYPE_HMAC);
    psa_set_key_bits(&attrs,128);
    psa_set_key_usage_flags(&attrs,PSA_KEY_USAGE_SIGN_MESSAGE|PSA_KEY_USAGE_VERIFY_MESSAGE);
    psa_set_key_algorithm(&attrs,RADIO_MAC);
    if (psa_import_key(&attrs,config+CQ4_KEY_AT,16,&radio_key)!=PSA_SUCCESS) {
        radio_key=MBEDTLS_SVC_KEY_ID_INIT;
        ESP_LOGE(TAG,"Group authentication unavailable");
        return false;
    }
    rediscover=true;
    return true;
}
static void use_config(uint32_t now) {
    const uint8_t *next=cq4_config();
    if (!memcmp(config,next,sizeof config)) return;
    const bool new_group=memcmp(config+CQ4_KEY_AT,next+CQ4_KEY_AT,19)!=0;
    rediscover|=config[CQ4_TX_AT]!=next[CQ4_TX_AT] || !cq4_le32(config);
    memcpy(config,next,sizeof config);
    tx_applied=-1;
    refresh_at=now;
    if (!new_group) return; // TX-only/version updates keep the episode and replay state.
    drop_scan();
    if (!mbedtls_svc_key_id_is_null(radio_key)) (void)psa_destroy_key(radio_key);
    radio_key=MBEDTLS_SVC_KEY_ID_INIT;
    memset(peers,0,sizeof peers);
    memset(peer_at,0,sizeof peer_at);
    memset(closed,0,sizeof closed);
    episode=heard=seen=mute_hint=0;
    observed=false;
    const uint16_t mask=cq4_le16(config+CQ4_MASK_AT);
    (void)cq_init(&group,config[CQ4_SLOT_AT],mask);
    rediscover=true;
    scan_at=now;
}
static void log_id(void) {
    char name[20];
    cq4_label(name);
    (void)ble_svc_gap_device_name_set(name);
    printf("CQ ID: %s\n",name);
}

static size_t execute_ops(uint8_t cmd,const uint8_t *input,uint8_t *out) {
    const uint32_t now=now_ms();
#if CQV_WIFI_ENABLED
    if (CQ_VEHICLE && cmd>=CQV_WIFI_BEGIN)
        return cqv_wifi_configure(cmd,input,out,now,cqv_generation(),cq4_cap());
#endif
    if (CQ_VEHICLE) return 0;
    if (cmd==CQV_MONITOR) {
        if (!cqv_monitor_save(input+CQ4_CAP_SIZE,out)) return 0;
        rediscover=true;
        refresh_at=now;
        return CQ4_ACK_SIZE;
    }
    if (cmd==CQ4_APPLY) {
        const bool committed=cq4_save_config(input+CQ4_CAP_SIZE,out);
        if (cq4_ready()) use_config(now); // A committed config remains applied even if signing needs a retry.
        const bool key_ok=cq4_ready() && load_group_key();
        const bool ok=committed && key_ok && tx_power();
        audio(now_ms());
        return ok ? CQ4_ACK_SIZE : 0;
    }
    if (cmd==CQ4_RING) {
        if (!drive(true)) return 0;
        find_ring=true;
        ring_at=now;
        out[0]=1;
        return 1;
    }
    if (cmd==CQ4_HISTORY) return cq4_read_history(out);
    if (cmd==CQ4_HISTORY_ACK) {
        if (!cq4_commit_history_ack(input+CQ4_CAP_SIZE)) return 0;
        out[0]=1;
        return 1;
    }
    if (cmd!=CQ4_STATUS) return 0;
    sensor_view(now);
    memcpy(out,config,4);
    cq4_put16(out+4,heard);
    cq4_put16(out+6,group.missing);
    const bool fresh=observed && now-observed_at<RECENT_MS;
    out[8]=(group.armed?1:0)|(imu_ok?2:0)|(alerting(now)?4:0)|(group.muted?8:0)|(fresh?16:0);
    return 9;
}
static bool valid_bond_key(const struct ble_store_value_sec *value) {
    return value->sc && value->ltk_present && value->key_size==16 &&
           value->peer_addr.type<=1 && cq4_nonzero(value->peer_addr.val,6);
}

static bool same_bond_record(const struct ble_store_value_sec *a,const struct ble_store_value_sec *b) {
    return valid_bond_key(a) && valid_bond_key(b) && !ble_addr_cmp(&a->peer_addr,&b->peer_addr) &&
        a->ediv==b->ediv && a->rand_num==b->rand_num && a->authenticated==b->authenticated &&
        !memcmp(a->ltk,b->ltk,sizeof a->ltk) && a->irk_present==b->irk_present &&
        (!a->irk_present || !memcmp(a->irk,b->irk,sizeof a->irk)) && a->csrk_present==b->csrk_present &&
        (!a->csrk_present || (a->sign_counter==b->sign_counter && !memcmp(a->csrk,b->csrk,sizeof a->csrk)));
}

static bool durable_bond(int type,const struct ble_store_value_sec *value,bool repair) {
    // ponytail: ESP-IDF 6.1's stock store inserts separately; repair only the matching on-disk slot.
    nvs_handle_t store;
    if (nvs_open("nimble_bond",repair ? NVS_READWRITE : NVS_READONLY,&store)!=ESP_OK) return false;
    struct ble_store_value_sec disk={0};
    const char *prefix=type==BLE_STORE_OBJ_TYPE_OUR_SEC ? "our_sec" : "peer_sec";
    bool ok=false;
    for (unsigned i=1;i<=CONFIG_BT_NIMBLE_MAX_BONDS;i++) {
        char key[16];
        snprintf(key,sizeof key,"%s_%u",prefix,i);
        size_t n=sizeof disk;
        const esp_err_t rc=nvs_get_blob(store,key,&disk,&n);
        if (rc==ESP_ERR_NVS_NOT_FOUND) continue;
        if (rc!=ESP_OK || n!=sizeof disk) break;
        if (ble_addr_cmp(&disk.peer_addr,&value->peer_addr)) continue;
        ok=same_bond_record(&disk,value);
        if (!ok && repair) {
            ok=nvs_set_blob(store,key,value,sizeof *value)==ESP_OK && nvs_commit(store)==ESP_OK &&
                nvs_get_blob(store,key,&disk,&n)==ESP_OK && n==sizeof disk && same_bond_record(&disk,value);
        }
        break;
    }
    mbedtls_platform_zeroize(&disk,sizeof disk);
    nvs_close(store);
    return ok;
}

static int bond_write(int type,const union ble_store_value *value) {
    if (bond_fault) return BLE_HS_ESTORE_FAIL;
    const bool sec=type==BLE_STORE_OBJ_TYPE_OUR_SEC || type==BLE_STORE_OBJ_TYPE_PEER_SEC;
    if (sec && !valid_bond_key(&value->sec)) return BLE_HS_EINVAL;
    int rc=ble_store_config_write(type,value);
    if (!rc && sec) {
        // Inside the SDK's store lock: use its raw read, not the locking public wrapper.
        union ble_store_key key={.sec={.peer_addr=value->sec.peer_addr}};
        union ble_store_value cached={0};
        if (ble_store_config_read(type,&key,&cached) || !same_bond_record(&cached.sec,&value->sec) ||
            !durable_bond(type,&cached.sec,true)) rc=BLE_HS_ESTORE_FAIL;
        mbedtls_platform_zeroize(&cached,sizeof cached);
    }
    // NimBLE may change its RAM cache before NVS fails, then ignore the write error in SMP.
    if (rc && sec) {
        bond_fault=true;
        ESP_LOGE(TAG,"BLE bond storage failed (%d)",rc);
    }
    return rc;
}

static bool bond_is_ready(const struct ble_gap_conn_desc *desc) {
    if (bond_fault || !desc->sec_state.bonded || !desc->sec_state.encrypted || desc->sec_state.key_size!=16)
        return false;
    if (desc->peer_id_addr.type>3 || !cq4_nonzero(desc->peer_id_addr.val,6)) return false;
    struct ble_store_key_sec key={.peer_addr=desc->peer_id_addr};
    key.peer_addr.type &= 1; // Map resolved identity types to public/random store keys.
    struct ble_store_value_sec ours={0}, peer={0};
    const bool valid=ble_store_read_our_sec(&key,&ours)==0 && ble_store_read_peer_sec(&key,&peer)==0 &&
        valid_bond_key(&ours) && valid_bond_key(&peer) && !memcmp(ours.ltk,peer.ltk,sizeof ours.ltk) &&
        durable_bond(BLE_STORE_OBJ_TYPE_OUR_SEC,&ours,false) && durable_bond(BLE_STORE_OBJ_TYPE_PEER_SEC,&peer,false);
    mbedtls_platform_zeroize(&ours,sizeof ours);
    mbedtls_platform_zeroize(&peer,sizeof peer);
    return valid;
}

static int access(uint16_t handle,uint16_t attr,struct ble_gatt_access_ctxt *ctx,void *arg) {
    (void)attr;
    const bool is_claim=arg==NULL;
    if (!cq4_ready() || disconnecting || handle==BLE_HS_CONN_HANDLE_NONE || handle!=conn) return BLE_ATT_ERR_UNLIKELY;
    struct ble_gap_conn_desc desc;
    if (ble_gap_conn_find(handle,&desc) || !desc.sec_state.encrypted) return BLE_ATT_ERR_INSUFFICIENT_ENC;
    if (desc.sec_state.key_size<16) return BLE_ATT_ERR_INSUFFICIENT_KEY_SZ;
    if (!bond_ok || bond_fault) return BLE_ATT_ERR_INSUFFICIENT_ENC;
    if (ctx->offset) return BLE_ATT_ERR_INVALID_OFFSET;
    uint8_t frame[CQ_CLAIM_FRAME_SIZE];
    const uint32_t now=now_ms();
    activity_at=now;
    if (ctx->op==BLE_GATT_ACCESS_OP_READ_CHR) {
        const size_t n=is_claim ? cq3_read(&claim,frame) : cq4_ops_read(&ops,frame,now);
        return os_mbuf_append(ctx->om,frame,n)==0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    if (ctx->op!=BLE_GATT_ACCESS_OP_WRITE_CHR) return BLE_ATT_ERR_WRITE_NOT_PERMITTED;
    const size_t n=OS_MBUF_PKTLEN(ctx->om);
    if (!n || n>sizeof frame || os_mbuf_copydata(ctx->om,0,n,frame)) {
        if (is_claim) { cq3_close(&claim); claim.attempted=true; }
        else cq4_ops_close(&ops);
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    }
    if (!is_claim) return cq4_ops_write(&ops,frame,n,now,cq4_cap(),cq4_nearby_cap(),execute_ops)
        ? 0 : BLE_ATT_ERR_UNLIKELY;
    uint8_t hint[69];
    if (frame[0]==0) cq4_hint(hint);
    if (!cq3_write(&claim,frame,n,frame[0]==0 ? hint : NULL)) return BLE_ATT_ERR_UNLIKELY;
    cq4_claim_sample(&claim,now,gpio_get_level(BUTTON)==0); // Arm at the final fragment, not at GATT connect.
    return 0;
}
static const struct ble_gatt_svc_def services[]={
    // Static ATT database, so no writable Client Supported Features or Service Changed CCCD.
    {.type=BLE_GATT_SVC_TYPE_PRIMARY,.uuid=BLE_UUID16_DECLARE(BLE_GATT_SVC_UUID16)},
    {.type=BLE_GATT_SVC_TYPE_PRIMARY,.uuid=&ordinary_uuid.u,
     .characteristics=(const struct ble_gatt_chr_def[]){
         {.uuid=&claim_uuid.u,.access_cb=access,.min_key_size=16,
          .flags=BLE_GATT_CHR_F_READ|BLE_GATT_CHR_F_WRITE|BLE_GATT_CHR_F_READ_ENC|BLE_GATT_CHR_F_WRITE_ENC},
         {.uuid=&ops_uuid.u,.access_cb=access,.arg=(void *)&ops_uuid,.min_key_size=16,
          .flags=BLE_GATT_CHR_F_READ|BLE_GATT_CHR_F_WRITE|BLE_GATT_CHR_F_READ_ENC|BLE_GATT_CHR_F_WRITE_ENC},
         {0}
     }},
    {0}
};

static void session(uint16_t handle,uint32_t now) {
#if CQV_WIFI_ENABLED
    cqv_wifi_cancel();
#endif
    conn=handle;
    bond_ok=false;
    disconnecting=false;
    connected_at=activity_at=now;
    cq3_close(&claim);
    cq4_ops_close(&ops);
    scan_interrupted|=scan_running;
    rediscover=true;
    advertise_at=now+40;
}
static int gap_event(struct ble_gap_event *event,void *arg) {
    (void)arg;
    const uint32_t now=now_ms();
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status) advertise_at=now+180;
        else session(event->connect.conn_handle,now);
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        session(BLE_HS_CONN_HANDLE_NONE,now);
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertise_at=now+180;
        break;
    case BLE_GAP_EVENT_ENC_CHANGE: {
        if (conn!=event->enc_change.conn_handle) break;
        struct ble_gap_conn_desc desc;
        bond_ok=!event->enc_change.status && !ble_gap_conn_find(conn,&desc) && bond_is_ready(&desc);
        if (!bond_ok) {
            cq3_close(&claim);
            cq4_ops_close(&ops);
        }
        break;
    }
    case BLE_GAP_EVENT_REPEAT_PAIRING:
        // Never discard a working bond in response to an unauthenticated peer request.
        return BLE_GAP_REPEAT_PAIRING_IGNORE;
    default: break;
    }
    return 0;
}
static bool tx_power(void) {
    static const esp_power_level_t levels[]={ESP_PWR_LVL_N12,ESP_PWR_LVL_N0,ESP_PWR_LVL_P9};
    const unsigned desired=cq4_le32(config) ? config[CQ4_TX_AT] : 1;
    if (tx_applied==(int)desired) return true;
    const esp_err_t err=esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_ADV,levels[desired]);
    if (err==ESP_OK) tx_applied=desired;
    if (err!=tx_fault) {
        if (err!=ESP_OK) ESP_LOGW(TAG,"Advertising TX setting unavailable: %s",esp_err_to_name(err));
        tx_fault=err;
    }
    return err==ESP_OK;
}
static int monitor_fields(const uint8_t *key) {
    if (monitor_seq==UINT32_MAX) return BLE_HS_EINVAL;
    uint8_t data[19]={0xff,0xff,0xa5};
    cq4_put32(data+3,cq4_boot());
    cq4_put32(data+7,++monitor_seq);
    psa_key_attributes_t attrs=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attrs,PSA_KEY_TYPE_HMAC);
    psa_set_key_bits(&attrs,128);
    psa_set_key_usage_flags(&attrs,PSA_KEY_USAGE_SIGN_MESSAGE);
    psa_set_key_algorithm(&attrs,RADIO_MAC);
    mbedtls_svc_key_id_t id;
    if (psa_import_key(&attrs,key,16,&id)!=PSA_SUCCESS) return BLE_HS_EUNKNOWN;
    size_t n;
    const bool signed_frame=psa_mac_compute(id,RADIO_MAC,data+2,9,data+11,8,&n)==PSA_SUCCESS && n==8;
    (void)psa_destroy_key(id);
    if (!signed_frame) return BLE_HS_EUNKNOWN;
    const struct ble_hs_adv_fields fields={.flags=primary_adv.flags,.mfg_data=data,.mfg_data_len=sizeof data};
    return ble_gap_adv_set_fields(&fields);
}
static int primary_fields(uint32_t now) {
    const uint8_t *key=cqv_monitor_key();
    if (key && (!grouped() || (++monitor_slot&3u)==1)) return monitor_fields(key);
    if (!grouped()) return ble_gap_adv_set_fields(&primary_adv);
    if (seq==UINT32_MAX) return BLE_HS_EINVAL;
    // Flags(3) + manufacturer AD(2+2+24) = 31. Separate from company 0xffff used by Android.
    uint8_t manufacturer[2+CQ4_RADIO_SIZE]={0xfe,0xff};
    const bool hint=mute_hint && now-mute_at<PEER_MUTE_MS;
    cq4_peer local={.boot=cq4_boot(),.seq=++seq,.episode=episode,
                    .missing=group.missing ? group.missing : group.muted ? group.muted : hint ? mute_hint : 0,
                    .slot=config[CQ4_SLOT_AT],.flags=moving ? CQ4_RADIO_MOVING : 0};
    if (local.missing) {
        if (group.muted || hint) local.flags|=CQ4_RADIO_MUTED;
        if (buzzer_ok && imu_ok && group.missing && (moving || group.representative==group.self))
            local.flags|=CQ4_RADIO_CANDIDATE;
        if (alerting(now)) local.flags|=CQ4_RADIO_LEADER;
    }
    uint8_t *packet=manufacturer+2;
    cq4_radio_pack(packet,&local);
    size_t n=0;
    if (psa_mac_compute(radio_key,RADIO_MAC,packet,CQ4_RADIO_BODY,packet+CQ4_RADIO_BODY,8,&n)!=PSA_SUCCESS || n!=8)
        return BLE_HS_EUNKNOWN;
    const struct ble_hs_adv_fields fields={.flags=primary_adv.flags,.mfg_data=manufacturer,.mfg_data_len=sizeof manufacturer};
    return ble_gap_adv_set_fields(&fields);
}
static void advertising(uint32_t now) {
    if (!due(now,advertise_at)) return;
    advertise_at=now; // Keep the wrap-safe deadline current during indefinite advertising.
    int rc=0;
    const bool active_peer=grouped() || cqv_monitor_key();
    const bool should=cq4_ready() && !disconnecting && (!linked() || active_peer);
    const bool refresh=active_peer && due(now,refresh_at);
    if (ble_gap_adv_active()) {
        if (!should || rediscover || (refresh && refresh_by_restart)) {
            rc=ble_gap_adv_stop();
            advertise_at=now+40; // Restart in another host event context.
        } else if (refresh) {
            rc=primary_fields(now);
            if (rc) refresh_by_restart=rediscover=true; // Some controllers require advertising stopped.
            refresh_at=now+ADV_FRAME_MS;
        }
    } else if (should) {
        if (!address_set && !linked()) {
            uint8_t address[6];
            cq4_ble_address(address);
            rc=ble_hs_id_set_rnd(address);
            address_set=!rc;
        }
        if (!rc && address_set) {
            (void)tx_power();
            rc=primary_fields(now);
            if (!rc && !linked()) {
                uint8_t manufacturer[11];
                cq4_discovery(manufacturer);
                const struct ble_hs_adv_fields response={.uuids128=&ordinary_uuid,.num_uuids128=1,
                    .uuids128_is_complete=1,.mfg_data=manufacturer,.mfg_data_len=sizeof manufacturer};
                rc=ble_gap_adv_rsp_set_fields(&response);
            }
            if (!rc) {
                const struct ble_gap_adv_params p={.conn_mode=linked()?BLE_GAP_CONN_MODE_NON:BLE_GAP_CONN_MODE_UND,
                    .disc_mode=linked()?BLE_GAP_DISC_MODE_NON:BLE_GAP_DISC_MODE_GEN,
                    .itvl_min=active_peer?192:800,.itvl_max=active_peer?224:960};
                rc=ble_gap_adv_start(BLE_OWN_ADDR_RANDOM,NULL,BLE_HS_FOREVER,&p,gap_event,NULL);
            }
            if (!rc) { rediscover=false; refresh_at=now+ADV_FRAME_MS; }
        }
    }
    if (rc && rc!=BLE_HS_EALREADY) {
        if (rc!=adv_fault) ESP_LOGW(TAG,"Advertising unavailable rc=%d",rc);
        adv_fault=rc;
        if (!(refresh_by_restart && ble_gap_adv_active())) advertise_at=now+700;
    } else adv_fault=0;
}

static bool recent_peer(unsigned i,uint32_t now) {
    return peers[i].seq && now-peer_at[i]<PEER_MUTE_MS;
}
static void merge_mutes(uint32_t now) {
    if (!group.missing || !episode) return;
    for (unsigned i=0;i<16;i++) {
        if (recent_peer(i,now) && cq4_radio_mute(&peers[i],group.missing,closed[i])) {
            cq_silence(&group,group.missing);
            return;
        }
    }
}
static void scan_done(uint32_t now,bool valid) {
    scan_running=false;
    const uint16_t snapshot=seen|group.self;
    seen=0;
    scan_at=now+(fast_scan ? 25 : IDLE_GAP_MS);
    if (CQ_VEHICLE) {
#if CQV_WIFI_ENABLED
        // Ignore absence evidence if Wi-Fi used this shared radio during the window.
        valid=valid && !(scan_wifi_stamp&1u) && scan_wifi_stamp==cqv_wifi_rf_stamp();
#endif
        cqv_runtime_window(now,valid && !linked() && !scan_interrupted);
        return;
    }
    if (!valid) {
        invalid_window();
        if (!linked()) observed=false;
        return;
    }
    // A connection can steal receive airtime. Accept positive evidence, never age peers in that window.
    if ((linked() || scan_interrupted) && snapshot!=group.members) { invalid_window(); return; }
    sensor_view(now);
    uint16_t missing[16]={0}, candidates=moving && buzzer_ok ? group.self : 0, incumbents=0;
    for (unsigned i=0;i<16;i++) if (snapshot & (1u<<i)) {
        if (peers[i].flags&CQ4_RADIO_CANDIDATE) missing[i]=peers[i].missing;
        if (peers[i].flags & (CQ4_RADIO_MOVING|CQ4_RADIO_CANDIDATE)) candidates|=1u<<i;
    }
    observed=true;
    observed_at=now;
    heard=snapshot;
    const bool was_armed=group.armed;
    const uint16_t previous_missing=group.missing;
    cq_window_peers(&group,snapshot,candidates,true,snapshot,missing);
    if (was_armed && group.missing!=previous_missing)
        cq4_record_window(now,group.self,group.members,previous_missing,group.missing);
    for (unsigned i=0;i<16;i++) {
        if ((snapshot&(1u<<i)) && (peers[i].flags&CQ4_RADIO_LEADER) &&
            (missing[i]&group.missing) && cq4_stamp(peers[i].boot,peers[i].episode)>closed[i]) incumbents|=1u<<i;
    }
    cq_group_incumbents(&group,incumbents);
    if (group.stable>=3) {
        episode=mute_hint=0;
        for (unsigned i=0;i<16;i++) closed[i]=cq4_stamp(peers[i].boot,peers[i].seq);
    } else if (group.missing && !episode && seq!=UINT32_MAX) episode=seq+1;
    if (group.missing && (group.missing&mute_hint) && now-mute_at<PEER_MUTE_MS) cq_silence(&group,group.missing);
    merge_mutes(now);
    refresh_at=now;
    if (group.armed && snapshot!=group.members) scan_at=now+25;
}
static int scan_event(struct ble_gap_event *event,void *arg) {
    (void)arg;
    if (!scan_running || !cq4_ready() || !(CQ_VEHICLE ? cqv_runtime_seeking() : grouped())) return 0;
    const uint32_t now=now_ms();
    if (event->type==BLE_GAP_EVENT_DISC_COMPLETE) {
        scan_done(now,event->disc_complete.reason==0 && now-scan_started>=SCAN_MS-TICK_MS &&
                      now-scan_started<SCAN_MS+250);
        return 0;
    }
    if (event->type!=BLE_GAP_EVENT_DISC || event->disc.event_type==BLE_HCI_ADV_RPT_EVTYPE_SCAN_RSP) return 0;
    struct ble_hs_adv_fields fields;
    if (ble_hs_adv_parse_fields(&fields,event->disc.data,event->disc.length_data)) return 0;
    if (CQ_VEHICLE) {
        if (fields.mfg_data_len==19 && fields.mfg_data[0]==0xff && fields.mfg_data[1]==0xff)
            cqv_runtime_beacon(fields.mfg_data+2,now);
        return 0;
    }
    if (fields.mfg_data_len!=2+CQ4_RADIO_SIZE || fields.mfg_data[0]!=0xfe || fields.mfg_data[1]!=0xff) return 0;
    const uint8_t *p=fields.mfg_data+2;
    if (p[0]!=CQ4_RADIO_MARKER) return 0;
    const unsigned i=p[1]&15;
    const uint16_t bit=(uint16_t)(1u<<i);
    if (i==config[CQ4_SLOT_AT] || !(group.members&bit) ||
        cq4_stamp(cq4_le32(p+2),cq4_le32(p+6))<=cq4_stamp(peers[i].boot,peers[i].seq)) return 0;
    if (psa_mac_verify(radio_key,RADIO_MAC,p,CQ4_RADIO_BODY,p+CQ4_RADIO_BODY,8)!=PSA_SUCCESS ||
        !cq4_radio_accept(&peers[i],p,group.members,config[CQ4_SLOT_AT])) return 0;
    seen|=bit;
    peer_at[i]=now;
    if ((peers[i].missing&group.missing) && cq4_stamp(peers[i].boot,peers[i].episode)>closed[i] &&
        (peers[i].flags&(CQ4_RADIO_LEADER|CQ4_RADIO_MUTED))) {
        if (peers[i].flags&CQ4_RADIO_LEADER) cq_group_incumbents(&group,bit);
        if (peers[i].flags&CQ4_RADIO_MUTED) cq_silence(&group,group.missing);
        refresh_at=now;
        audio(now);
    }
    return 0;
}
static void scanning(uint32_t now) {
    // Do not take the controller into a scan while setting a fresh random address.
    if (!cq4_ready() || !address_set || !(CQ_VEHICLE ? cqv_runtime_seeking() : grouped())) { if (CQ_VEHICLE) drop_scan(); return; }
    const bool fast=CQ_VEHICLE ? moving : (moving || !group.armed || group.missing || (observed && heard!=group.members));
    if (scan_running) {
        if (now-scan_started>SCAN_MS+250 || !ble_gap_disc_active()) {
            drop_scan();
            scan_done(now,false);
        }
        return;
    }
    if (fast && !rf_busy) scan_at=now;
    rf_busy=fast;
    if (!due(now,scan_at)) return;
    const struct ble_gap_disc_params p={.passive=1,.itvl=160,.window=fast?112:64}; // 100 ms interval, 70 / 40 ms RX.
#if CQV_WIFI_ENABLED
    scan_wifi_stamp=cqv_wifi_rf_stamp();
#endif
    int rc=ble_gap_disc(BLE_OWN_ADDR_RANDOM,SCAN_MS,&p,scan_event,NULL);
    if (!rc) {
        if (scan_fault) ESP_LOGW(TAG,"Scan recovered");
        scan_fault=0;
        fast_scan=fast;
        scan_running=true;
        scan_interrupted=false;
        scan_started=now;
        seen=0;
    } else {
        if (rc==BLE_HS_EALREADY) (void)ble_gap_disc_cancel();
        if (scan_fault!=rc) ESP_LOGW(TAG,"Scan unavailable rc=%d",rc);
        scan_fault=rc;
        if (CQ_VEHICLE) cqv_runtime_window(now,false); else invalid_window();
        if (!linked()) observed=false;
        scan_at=now+700;
    }
}
static void silence(uint32_t now) {
    if (group.missing) cq_silence(&group,group.missing);
    else { // The alarm can reach this peer before its own local missing mask stabilizes.
        for (unsigned i=0;i<16;i++) {
            if (recent_peer(i,now) && (peers[i].flags&CQ4_RADIO_CANDIDATE) &&
                cq4_stamp(peers[i].boot,peers[i].episode)>closed[i])
                mute_hint|=peers[i].missing & (uint16_t)~group.self;
        }
        if (mute_hint) {
            mute_at=now;
            if (!episode && seq!=UINT32_MAX) episode=seq+1;
        }
    }
    refresh_at=now;
}
static void factory_reset(uint32_t now) {
    cq3_close(&claim);
    cq4_ops_close(&ops);
    find_ring=false;
    (void)drive(false);
    bond_ok=false;
    bond_fault=true; // Do not reuse cached keys, even if reset cannot complete.
    if (cq4_reset()) {
        esp_restart(); // Complete the staged reset before the controller restores any bonds.
        return;
    }
    ESP_LOGE(TAG,"Reset intent not confirmed; reboot before retrying");
    drop_scan();
    invalid_window();
    observed=false;
    rediscover=true;
    advertise_at=now;
    if (linked()) { disconnecting=true; terminate_at=now; }
}
static void tick(struct ble_npl_event *event) {
    (void)event;
    const uint32_t now=now_ms();
    sensor_view(now);
    if (observed && now-observed_at>=RECENT_MS) observed=false;
    if ((!imu_ok || !buzzer_ok) && group.representative==group.self) group.representative=0;
    const bool down=gpio_get_level(BUTTON)==0;
    const cq_button_event press=cq_button_sample(&button,now,down);
    if (!cq4_ready() && cq4_legacy_waiting() && press==CQ_BUTTON_RESET) {
        if (cq4_recover_legacy()) {
            session(BLE_HS_CONN_HANDLE_NONE,now);
            tx_applied=-1;
            log_id();
        }
    } else if (cq4_ready()) {
        if (press==CQ_BUTTON_RESET) factory_reset(now);
        else {
            if (mute_hint && now-mute_at>=PEER_MUTE_MS) mute_hint=0;
            const bool pairing=claim.status==CQ_CLAIM_WAITING && claim.press.state==CQ_WAITING;
            const bool owned_before=cq4_owned();
            if (linked() && !disconnecting) cq4_claim_sample(&claim,now,down);
            if (owned_before!=cq4_owned()) rediscover=true;
            if (!CQ_VEHICLE && press==CQ_BUTTON_SHORT && !pairing && cq4_owned()) silence(now);
        }
    }
    const bool pairing=cq4_ready() && claim.status==CQ_CLAIM_WAITING && claim.press.state==CQ_WAITING;
    gpio_set_level(LED,pairing || (cq4_ready() && !cq4_owned() && now%1000<90));
    if (CQ_VEHICLE) {
        const uint32_t sample=__atomic_load_n(&sensor_snapshot,__ATOMIC_RELAXED);
        cqv_runtime_tick(now,imu_ok,imu_ok && (sample&2));
    }
    if (ble_hs_synced()) {
        if (linked() && (!cq4_ready() || disconnecting || now-activity_at>=32000 || now-connected_at>=75000)) {
            if (!disconnecting || due(now,terminate_at)) {
                disconnecting=true;
                (void)ble_gap_terminate(conn,BLE_ERR_REM_USER_CONN_TERM);
                terminate_at=now+500;
            }
        }
        if (!cq4_ready()) { find_ring=false; drop_scan(); invalid_window(); }
        advertising(now);
        scanning(now);
    }
    audio(now_ms());
    if (ble_npl_callout_reset(&timer,ble_npl_time_ms_to_ticks32(TICK_MS))) ESP_LOGE(TAG,"Host timer unavailable");
}
static void reset_radio(int reason) {
    ble_npl_callout_stop(&timer);
    session(BLE_HS_CONN_HANDLE_NONE,now_ms());
    address_set=scan_running=find_ring=observed=false;
    invalid_window();
    (void)drive(false);
    ESP_LOGW(TAG,"BLE host reset reason=%d",reason);
}
static void sync_radio(void) {
    // On this SDK the host can reinitialize the store before sync, replacing the callbacks.
    ble_hs_cfg.store_write_cb=bond_write;
    const uint32_t now=now_ms();
    const bool identity=cq4_identity_start();
    if (!identity && !cq4_legacy_waiting()) {
        ESP_LOGE(TAG,"CQ4 identity unavailable; legacy/corrupt NVS left untouched");
        return;
    }
    session(BLE_HS_CONN_HANDLE_NONE,now);
    cq_button_start(&button,now,gpio_get_level(BUTTON)==0);
    if (identity) {
        use_config(now);
        (void)load_group_key();
        tx_applied=-1;
        log_id();
    } else ESP_LOGW(TAG,"Legacy identity preserved; physical reset required before CQ4 advertising");
    if (ble_npl_callout_reset(&timer,ble_npl_time_ms_to_ticks32(TICK_MS))) ESP_LOGE(TAG,"Host timer unavailable");
}
static void host_task(void *arg) { (void)arg; nimble_port_run(); nimble_port_freertos_deinit(); }

static i2c_master_dev_handle_t imu;
static i2c_master_bus_handle_t bus;
static cq_motion motion;
static uint32_t sensor_started;
static bool start_sensor(void) {
    if (!bus) {
        const i2c_master_bus_config_t cfg={.i2c_port=0,.sda_io_num=SDA,.scl_io_num=SCL,
            .clk_source=I2C_CLK_SRC_DEFAULT,.glitch_ignore_cnt=7,.flags.enable_internal_pullup=true};
        if (i2c_new_master_bus(&cfg,&bus)!=ESP_OK) return false;
    }
    for (uint16_t a=0x18;a<=0x19;a++) {
        if (i2c_master_probe(bus,a,25)!=ESP_OK) continue;
        i2c_device_config_t cfg={.device_address=a,.dev_addr_length=I2C_ADDR_BIT_LEN_7,.scl_speed_hz=100000};
        if (i2c_master_bus_add_device(bus,&cfg,&imu)!=ESP_OK) { imu=NULL; continue; }
        const uint8_t who=0x0f, high_res[]={0x23,0x88}, odr[]={0x20,0x37};
        uint8_t id=0;
        if (i2c_master_transmit_receive(imu,&who,1,&id,1,25)==ESP_OK && id==0x33 &&
            i2c_master_transmit(imu,high_res,sizeof high_res,25)==ESP_OK &&
            i2c_master_transmit(imu,odr,sizeof odr,25)==ESP_OK) {
            sensor_started=now_ms();
            return true;
        }
        i2c_master_bus_rm_device(imu);
        imu=NULL;
    }
    return false;
}
static void sample_sensor(void) {
    const uint8_t status=0x27, reg=0xa8; // OUT_X_L with auto-increment.
    uint8_t sample[7];
    bool read_ok=i2c_master_transmit_receive(imu,&status,1,sample,1,10)==ESP_OK;
    if (read_ok && (sample[0]&CQ_LIS3DH_XYZ_READY))
        read_ok=i2c_master_transmit_receive(imu,&reg,1,sample+1,6,10)==ESP_OK;
    const uint32_t now=now_ms();
    const bool recovering=!motion.valid;
    const cq_lis3dh_result result=cq_lis3dh_poll(&motion,now,sensor_started,read_ok ? sample : NULL);
    if (result==CQ_LIS3DH_WAIT) return;
    const bool valid=result==CQ_LIS3DH_SAMPLE;
    __atomic_store_n(&sensor_snapshot,(now&~3u)|(valid?1:0)|(motion.moving?2:0),__ATOMIC_RELAXED);
    if (!valid) {
        i2c_master_bus_rm_device(imu);
        imu=NULL;
        ESP_LOGW(TAG,"LIS3DH: %s",read_ok ? "no fresh sample" : "I2C read failed");
    } else if (recovering) printf("LIS3DH: fresh samples available\n");
}
void app_main(void) {
    gpio_config_t output={.pin_bit_mask=1ULL<<LED,.mode=GPIO_MODE_OUTPUT};
    ESP_ERROR_CHECK(gpio_config(&output));
    gpio_set_level(LED,0);
    output.pin_bit_mask=1ULL<<BUZZER;
    const bool buzzer_gpio=gpio_set_level(BUZZER,0)==ESP_OK && gpio_config(&output)==ESP_OK;
    if (!CQ_VEHICLE) {
        // CMT-8540S-SMT: external 4 kHz square wave, 50%; XTAL stays stable under DFS.
        const ledc_timer_config_t tone={.speed_mode=LEDC_LOW_SPEED_MODE,.timer_num=LEDC_TIMER_0,
            .duty_resolution=LEDC_TIMER_10_BIT,.freq_hz=4000,.clk_cfg=LEDC_USE_XTAL_CLK};
        const ledc_channel_config_t speaker={.gpio_num=BUZZER,.speed_mode=LEDC_LOW_SPEED_MODE,
            .channel=LEDC_CHANNEL_0,.timer_sel=LEDC_TIMER_0,.duty=0};
        buzzer_ok=buzzer_gpio && ledc_timer_config(&tone)==ESP_OK && ledc_channel_config(&speaker)==ESP_OK;
        if (!buzzer_ok) ESP_LOGE(TAG,"Buzzer PWM unavailable");
    }
    const gpio_config_t input={.pin_bit_mask=1ULL<<BUTTON,.mode=GPIO_MODE_INPUT,.pull_up_en=GPIO_PULLUP_ENABLE};
    ESP_ERROR_CHECK(gpio_config(&input));
    // ponytail: no sleep until RF duty, input wake and board current are measured.
    const esp_pm_config_t power={.max_freq_mhz=80,.min_freq_mhz=40};
    if (esp_pm_configure(&power)!=ESP_OK) ESP_LOGW(TAG,"Dynamic frequency scaling unavailable");
    if (nvs_flash_init()!=ESP_OK || !cq4_resume_reset()) {
        ESP_LOGE(TAG,"CQ4 storage unavailable or physical reset incomplete; BLE disabled");
        return;
    }
    if (nimble_port_init()!=ESP_OK) {
        ESP_LOGE(TAG,"Radio unavailable");
        return;
    }
    ble_svc_gap_init();
    ble_store_config_init();
    ble_hs_cfg.sm_io_cap=BLE_HS_IO_NO_INPUT_OUTPUT;
    ble_hs_cfg.sm_sc=1;
    ble_hs_cfg.sm_bonding=1;
    ble_hs_cfg.sm_our_key_dist=BLE_SM_PAIR_KEY_DIST_ENC|BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist=BLE_SM_PAIR_KEY_DIST_ENC|BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_mitm=0;
    ble_hs_cfg.sync_cb=sync_radio;
    ble_hs_cfg.reset_cb=reset_radio;
    ESP_ERROR_CHECK(ble_gatts_count_cfg(services));
    ESP_ERROR_CHECK(ble_gatts_add_svcs(services));
    ESP_ERROR_CHECK(ble_npl_callout_init(&timer,nimble_port_get_dflt_eventq(),tick,NULL));
    if (CQ_VEHICLE) cqv_runtime_start();
    nimble_port_freertos_init(host_task);
    if (!start_sensor()) ESP_LOGW(TAG,"Accelerometer unavailable");
    for (;;) {
        if (imu) sample_sensor();
        else if (!start_sensor()) { vTaskDelay(pdMS_TO_TICKS(5000)); continue; }
        vTaskDelay(pdMS_TO_TICKS(40));
    }
}
