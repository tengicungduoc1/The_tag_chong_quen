"""Run the firmware BLE identity, GATT gate and physical reset with SDK boundary doubles."""
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
main = (root / 'src/main.c').read_text(encoding='utf-8')
owner = (root / 'src/ownership_esp.c').read_text(encoding='utf-8')


def fn(text, name):
    match = re.search(rf'^\w[^\n]*\b{name}\([^\n]*\) \{{.*?^\}}', text, re.M | re.S)
    return match.group() if match else ''


setup = main.split('        if (!address_set && !linked()) {', 1)[1].split('\n        }', 1)[0]
gate = fn(main, 'access').split('    if (ctx->offset)', 1)[0]
assert gate and setup
# SDK substitutes affect only device I/O. The address, GATT and reset logic below is production C.
harness = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

enum { BLE_HS_CONN_HANDLE_NONE=65535, BLE_HS_ENOENT=5, BLE_HS_EINVAL=3, BLE_HS_ESTORE_FAIL=28,
       BLE_STORE_OBJ_TYPE_OUR_SEC=1, BLE_STORE_OBJ_TYPE_PEER_SEC=2, BLE_ADDR_RANDOM=1,
       BLE_ATT_ERR_UNLIKELY=14, BLE_ATT_ERR_INSUFFICIENT_ENC=15, BLE_ATT_ERR_INSUFFICIENT_KEY_SZ=12,
       ESP_OK=0, ESP_ERR_NVS_NOT_FOUND=0x1102, ESP_ERR_NVS_INVALID_LENGTH=0x110c,
       NVS_READONLY=0, NVS_READWRITE=1 };
#define CONFIG_BT_NIMBLE_MAX_BONDS 3
#define RECORD_KEY "owner_cfg_v1"
#define RESET_KEY "reset_v1"
typedef int nvs_handle_t;
typedef int esp_err_t;
typedef struct { uint8_t type, val[6]; } ble_addr_t;
#define BLE_ADDR_ANY (&(ble_addr_t){0})
struct ble_gap_conn_desc {
    ble_addr_t peer_id_addr;
    struct { int bonded, encrypted, key_size; } sec_state;
};
struct ble_store_value_sec {
    ble_addr_t peer_addr;
    uint8_t sc, ltk_present, key_size, authenticated, irk_present, csrk_present;
    uint16_t ediv, bond_count;
    uint64_t rand_num;
    uint32_t sign_counter;
    uint8_t ltk[16], irk[16], csrk[16];
};
struct ble_store_key_sec { ble_addr_t peer_addr; };
union ble_store_key { struct ble_store_key_sec sec; };
union ble_store_value { struct ble_store_value_sec sec; };
struct ble_gatt_access_ctxt { int offset; };
#define ESP_LOGE(tag, ...) ((void)(tag))
static const char *TAG="test";
static bool ready=true, address_set, encrypted=true;
static bool bond_ok, bond_fault, disconnecting, find_ring, observed, rediscover;
static uint32_t advertise_at, terminate_at;
static uint16_t conn=BLE_HS_CONN_HANDLE_NONE;
static uint8_t id[8], ota[6], claim, ops;
static unsigned erases, reboots;
static struct ble_store_value_sec ram[3][3], disk[3][3], staged_sec;
static int staged_type, staged_slot;
static bool erase_pending, remove_marker, fail_key, fail_record, fail_marker_cleanup;
typedef struct { uint8_t digest[32], generation[4], boot[4], owner[16], cap[16], config[24]; } record_t;
static record_t saved, disk_record, staged_record;
static bool record_pending;
static uint32_t disk_marker, staged_marker;
static nvs_handle_t nvs=2;
static inline bool cq4_ready(void) { return ready; }
static inline bool linked(void) { return conn!=BLE_HS_CONN_HANDLE_NONE; }
static inline bool cq4_nonzero(const uint8_t *p,size_t n) {
    for (size_t i=0;i<n;i++) if (p[i]) return true;
    return false;
}
static inline uint32_t cq4_le32(const uint8_t *p) {
    return p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24;
}
static inline int ble_addr_cmp(const ble_addr_t *a,const ble_addr_t *b) {
    return a->type!=b->type || memcmp(a->val,b->val,6);
}
static inline bool hash(const uint8_t *p,size_t n,uint8_t out[32]) {
    assert(n==36);
    for (size_t i=0;i<32;i++) out[i]=(uint8_t)(p[i]+i+p[35]);
    return true;
}
static inline int ble_hs_id_gen_rnd(int nrpa,ble_addr_t *addr) {
    static uint8_t next=0;
    assert(!nrpa);
    *addr=(ble_addr_t){.type=BLE_ADDR_RANDOM,.val={++next,2,3,4,5,0xc6}};
    return 0;
}
static inline int ble_hs_id_set_rnd(const uint8_t *a) { memcpy(ota,a,6); return 0; }
static inline int ble_gap_conn_find(uint16_t handle,struct ble_gap_conn_desc *desc) {
    assert(handle==conn);
    *desc=(struct ble_gap_conn_desc){.peer_id_addr={.type=3,.val={1}},
                                    .sec_state={1,encrypted,16}};
    return 0;
}
static int ble_store_config_read(int type,const union ble_store_key *k,union ble_store_value *v) {
    for (int i=0;i<3;i++) if (ram[type][i].ltk_present && !ble_addr_cmp(&k->sec.peer_addr,&ram[type][i].peer_addr)) {
        v->sec=ram[type][i];
        return 0;
    }
    return BLE_HS_ENOENT;
}
static int ble_store_config_write(int type,const union ble_store_value *v) {
    // The installed SDK persists inserts, but equal-count updates can change RAM only.
    for (int i=0;i<3;i++) if (ram[type][i].ltk_present && !ble_addr_cmp(&v->sec.peer_addr,&ram[type][i].peer_addr)) {
        ram[type][i]=v->sec;
        return 0;
    }
    for (int i=0;i<3;i++) if (!ram[type][i].ltk_present) {
        ram[type][i]=v->sec;
        if (fail_key) return BLE_HS_ESTORE_FAIL;
        disk[type][i]=v->sec;
        return 0;
    }
    return BLE_HS_ESTORE_FAIL;
}
static int read_sec(int type,const struct ble_store_key_sec *k,struct ble_store_value_sec *v) {
    union ble_store_value value={0};
    int rc=ble_store_config_read(type,&(union ble_store_key){.sec=*k},&value);
    if (!rc) *v=value.sec;
    return rc;
}
static inline int ble_store_read_our_sec(const struct ble_store_key_sec *k,struct ble_store_value_sec *v) {
    return read_sec(BLE_STORE_OBJ_TYPE_OUR_SEC,k,v);
}
static inline int ble_store_read_peer_sec(const struct ble_store_key_sec *k,struct ble_store_value_sec *v) {
    return read_sec(BLE_STORE_OBJ_TYPE_PEER_SEC,k,v);
}
static inline int nvs_open(const char *name,int mode,nvs_handle_t *store) {
    (void)mode;
    if (!strcmp(name,"nimble_bond")) *store=1;
    else { assert(!strcmp(name,CQ_VEHICLE ? "cqv_box" : "cq4_tag")); *store=2; }
    return ESP_OK;
}
static int read_blob(void *out,size_t *n,const void *src,size_t size) {
    if (*n<size) return ESP_ERR_NVS_INVALID_LENGTH;
    memcpy(out,src,size); *n=size; return ESP_OK;
}
static int slot_for(const char *name,int *slot) {
    int type=strncmp(name,"our_sec_",8)==0 ? BLE_STORE_OBJ_TYPE_OUR_SEC : BLE_STORE_OBJ_TYPE_PEER_SEC;
    *slot=name[strlen(name)-1]-'1';
    assert(*slot>=0 && *slot<3 && (!strncmp(name,"our_sec_",8) || !strncmp(name,"peer_sec_",9)));
    return type;
}
static int nvs_get_blob(nvs_handle_t h,const char *name,void *out,size_t *n) {
    if (h==2) { assert(!strcmp(name,RECORD_KEY)); return read_blob(out,n,&disk_record,sizeof disk_record); }
    int slot, type=slot_for(name,&slot);
    return disk[type][slot].ltk_present ? read_blob(out,n,&disk[type][slot],sizeof disk[type][slot]) : ESP_ERR_NVS_NOT_FOUND;
}
static int nvs_set_blob(nvs_handle_t h,const char *name,const void *in,size_t n) {
    if (h==2) {
        assert(!strcmp(name,RECORD_KEY) && n==sizeof staged_record);
        memcpy(&staged_record,in,n); record_pending=true;
    } else {
        assert(n==sizeof staged_sec);
        staged_type=slot_for(name,&staged_slot); memcpy(&staged_sec,in,n);
    }
    return ESP_OK;
}
static int nvs_get_u32(nvs_handle_t h,const char *name,uint32_t *v) {
    assert(h==2 && !strcmp(name,RESET_KEY)); *v=disk_marker;
    return disk_marker ? ESP_OK : ESP_ERR_NVS_NOT_FOUND;
}
static int nvs_set_u32(nvs_handle_t h,const char *name,uint32_t v) {
    assert(h==2 && !strcmp(name,RESET_KEY)); staged_marker=v; return ESP_OK;
}
static int nvs_erase_key(nvs_handle_t h,const char *name) {
    assert(h==2 && !strcmp(name,RESET_KEY) && disk_marker); remove_marker=true; return ESP_OK;
}
static inline int nvs_erase_all(nvs_handle_t h) { assert(h==1); erase_pending=true; return ESP_OK; }
static int nvs_commit(nvs_handle_t h) {
    if (h==1) {
        if (fail_key) return BLE_HS_ESTORE_FAIL;
        if (erase_pending) { memset(disk,0,sizeof disk); erases++; }
        if (staged_type) disk[staged_type][staged_slot]=staged_sec;
    } else {
        if ((record_pending && fail_record) || (remove_marker && fail_marker_cleanup)) return BLE_HS_ESTORE_FAIL;
        if (record_pending) disk_record=staged_record;
        if (staged_marker) disk_marker=staged_marker;
        if (remove_marker) disk_marker=0;
        record_pending=remove_marker=false; staged_marker=0;
    }
    return ESP_OK;
}
static inline void nvs_close(nvs_handle_t h) {
    if (h==1) { erase_pending=false; staged_type=0; }
    else { remove_marker=record_pending=false; staged_marker=0; }
}
static inline void mbedtls_platform_zeroize(void *p,size_t n) { memset(p,0,n); }
static inline void cq3_close(uint8_t *v) { (void)v; }
static inline void cq4_ops_close(uint8_t *v) { (void)v; }
static inline int drive(bool on) { return !on; }
#ifndef CHECK_RECOVERY
static inline bool cq4_reset(void) {
    if (fail_record) return false;
    ++disk_record.generation[3]; return true;
}
#endif
static inline void drop_scan(void) {}
static inline void invalid_window(void) {}
static inline void esp_restart(void) { ++reboots; }
'''
checks = r'''
int main(int argc,char **argv) {
    assert(argc==2);
    if (!strcmp(argv[1],"reset")) {
        saved=(record_t){.digest={1},.generation={0,0,0,7},.boot={2},.owner={3},.cap={4},.config={5}};
        disk_record=saved;
        fail_record=true;
        factory_reset(0);
        assert(!erases && "A physical reset must commit intent before erasing Bluetooth keys");
#ifdef CHECK_RECOVERY
        assert(reboots==1 && disk_marker==8 && disk_record.generation[3]==7);
        assert(!cq4_resume_reset() && disk_marker==8 && disk_record.generation[3]==7 && erases==1);
        fail_record=false;
        fail_marker_cleanup=true;
        assert(!cq4_resume_reset() && disk_marker==8 && disk_record.generation[3]==8);
        fail_marker_cleanup=false;
        assert(cq4_resume_reset() && disk_marker==0 && disk_record.generation[3]==8);
        assert(disk_record.digest[0]==1 && disk_record.boot[0]==2);
        assert(!disk_record.owner[0] && !disk_record.cap[0] && !disk_record.config[0]);
        unsigned prior=erases;
        assert(cq4_resume_reset() && erases==prior && disk_record.generation[3]==8);
#endif
        puts("PASS: interrupted physical reset resumes before BLE, advances generation once");
        return 0;
    }
    assert(update_id() && set_address()==0);
    uint8_t first[6]; memcpy(first,ota,6);
    assert((first[5]&0xc0)==0xc0);
    ++saved.boot[0]; address_set=false;
    assert(update_id() && set_address()==0);
    assert(!memcmp(first,ota,6) && "BLE address must survive normal reboot");
    ++saved.generation[3]; address_set=false;
    assert(update_id() && set_address()==0 && memcmp(first,ota,6));
    assert(!ready || address_set);
    conn=1;
    struct ble_gatt_access_ctxt ctx={0};
    struct ble_gap_conn_desc desc;
    assert(!ble_gap_conn_find(conn,&desc));
    assert(access(conn,0,&ctx,0)==BLE_ATT_ERR_INSUFFICIENT_ENC);
    union ble_store_value key={.sec={.peer_addr={.type=1,.val={1}},.ltk_present=1,.key_size=16,.ltk={42}}};
    assert(bond_write(BLE_STORE_OBJ_TYPE_OUR_SEC,&key)!=0);
    key.sec.sc=1;
    // Seed only the local slot for this peer, plus an unrelated peer in a later slot.
    disk[1][0]=ram[1][0]=key.sec;
    disk[1][0].ltk[0]=ram[1][0].ltk[0]=41;
    disk[1][2]=ram[1][2]=key.sec;
    disk[1][2].peer_addr.val[0]=ram[1][2].peer_addr.val[0]=7;
    assert(!bond_write(BLE_STORE_OBJ_TYPE_OUR_SEC,&key));
    assert(!bond_write(BLE_STORE_OBJ_TYPE_PEER_SEC,&key));
    assert(disk[1][0].ltk[0]==42 && "Replacement bond must update NVS even if the record count is unchanged");
    assert(disk[1][2].peer_addr.val[0]==7 && disk[1][2].ltk[0]==42);
    memcpy(ram,disk,sizeof ram);
    assert(bond_is_ready(&desc));
    disk[1][0].ltk[0]=41;
    assert(!bond_is_ready(&desc));
    disk[1][0].ltk[0]=42;
    bond_ok=true;
    assert(!access(conn,0,&ctx,0));
    encrypted=false;
    assert(access(conn,0,&ctx,0)==BLE_ATT_ERR_INSUFFICIENT_ENC);
    encrypted=true;
    key.sec.ltk[0]=43; fail_key=true;
    assert(bond_write(BLE_STORE_OBJ_TYPE_OUR_SEC,&key)!=0 && !bond_is_ready(&desc));
    assert(access(conn,0,&ctx,0)==BLE_ATT_ERR_INSUFFICIENT_ENC);
    assert(disk[1][0].ltk[0]==42);
    puts("PASS: stable address, complete durable bond, fail-closed GATT, unrelated bond preserved");
}
'''
recovery = bool(fn(owner, 'cq4_resume_reset'))
parts = [fn(owner, 'update_id'), fn(owner, 'cq4_ble_address'),
         'static int set_address(void) { int rc=0;'+setup+'\nreturn rc; }',
         *(fn(main, name) for name in ('valid_bond_key', 'same_bond_record', 'durable_bond', 'bond_write', 'bond_is_ready')),
         gate+'\n(void)ctx; (void)is_claim; return 0; }',
         fn(owner, 'persist_record'), fn(owner, 'record_generation'),
         fn(owner, 'clear_bonds') or fn(main, 'clear_bonds'),
         fn(owner, 'cq4_resume_reset'), fn(owner, 'cq4_reset') if recovery else '',
         fn(main, 'factory_reset')]
cc = Path(shutil.which('gcc') or 'gcc')
flags = ['-std=c11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-function', '-Wno-unused-variable']
if os.name == 'nt' and (cc.parent / 'ld.bfd.exe').is_file() and not (cc.parent / 'ld.exe').is_file():
    flags += ['-fuse-ld=bfd', '-B', cc.parent.as_posix() + '/']
if recovery:
    flags += ['-DCHECK_RECOVERY']
with TemporaryDirectory(prefix='cq-bond-check-', dir=os.environ.get('TMPDIR')) as folder:
    c = Path(folder) / 'check.c'
    namespace = re.search(r'^#define IDENTITY_NS .+$', owner, re.M).group()
    c.write_text(namespace + '\n' + harness + '\n' + '\n'.join(parts) + checks, encoding='utf-8')
    exe = c.with_suffix('.exe')
    for profile in (0, 1):
        subprocess.run([cc, *flags, f'-DCQ_VEHICLE={profile}', c, '-o', exe], check=True)
        for mode in ('bond', 'reset'):
            subprocess.run([exe, mode], check=True)
