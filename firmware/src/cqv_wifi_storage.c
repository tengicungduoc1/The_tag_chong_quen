#include "cqv_wifi_storage.h"
#include "cq4.h"
#include "mbedtls/platform_util.h"
#include "psa/crypto.h"
#include <string.h>

static bool mac(const uint8_t cap[16],const uint8_t *msg,size_t n,uint8_t out[32]) {
    if (!cap || !cq4_nonzero(cap,16)) return false;
    const psa_algorithm_t alg=PSA_ALG_HMAC(PSA_ALG_SHA_256);
    psa_key_attributes_t attrs=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attrs,PSA_KEY_TYPE_HMAC);
    psa_set_key_bits(&attrs,128);
    psa_set_key_algorithm(&attrs,alg);
    psa_set_key_usage_flags(&attrs,PSA_KEY_USAGE_SIGN_MESSAGE);
    mbedtls_svc_key_id_t key;
    if (psa_import_key(&attrs,cap,16,&key)!=PSA_SUCCESS) return false;
    size_t size=0;
    const bool ok=psa_mac_compute(key,alg,msg,n,out,32,&size)==PSA_SUCCESS && size==32;
    (void)psa_destroy_key(key);
    return ok;
}

bool cqv_wifi_settings_valid(const uint8_t p[CQV_WIFI_PLAIN]) {
    const unsigned ssid=p[0], pass=p[1];
    if (ssid>32 || pass>63 || (ssid ? pass<8 : pass!=0)) return false;
    for (unsigned i=0;i<32;i++) if ((p[i+2]!=0)!=(i<ssid)) return false;
    for (unsigned i=0;i<63;i++) {
        const uint8_t c=p[i+34];
        if (i<pass ? (c<32 || c>126) : c!=0) return false;
    }
    return true;
}

bool cqv_wifi_open(const cqv_wifi_saved *record,const uint8_t cap[16],uint8_t plain[CQV_WIFI_PLAIN]) {
    static const uint8_t label[]="cqv-wifi-key-v1", aad[]="cqv-wifi-set-v1";
    uint8_t derived[32];
    psa_key_attributes_t attrs=PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attrs,PSA_KEY_TYPE_AES);
    psa_set_key_bits(&attrs,128);
    psa_set_key_algorithm(&attrs,PSA_ALG_GCM);
    psa_set_key_usage_flags(&attrs,PSA_KEY_USAGE_DECRYPT);
    mbedtls_svc_key_id_t key;
    const bool imported=mac(cap,label,sizeof label-1,derived) && psa_import_key(&attrs,derived,16,&key)==PSA_SUCCESS;
    mbedtls_platform_zeroize(derived,sizeof derived);
    bool ok=false;
    if (imported) {
        size_t n=0;
        ok=psa_aead_decrypt(key,PSA_ALG_GCM,record->sealed,CQV_WIFI_NONCE,aad,sizeof aad-1,
            record->sealed+CQV_WIFI_NONCE,CQV_WIFI_PLAIN+CQV_WIFI_TAG,plain,CQV_WIFI_PLAIN,&n)==PSA_SUCCESS &&
            n==CQV_WIFI_PLAIN && cqv_wifi_settings_valid(plain);
        (void)psa_destroy_key(key);
    }
    if (!ok) mbedtls_platform_zeroize(plain,CQV_WIFI_PLAIN);
    return ok;
}

static bool proof(const uint8_t cap[16],const char *label,const uint8_t nonce[12],const uint8_t *other,unsigned size,uint8_t out[16]) {
    uint8_t msg[48], result[32];
    const size_t n=strlen(label);
    if (n+12+size>sizeof msg) return false;
    memcpy(msg,label,n);
    memcpy(msg+n,nonce,12);
    memcpy(msg+n+12,other,size);
    const bool ok=mac(cap,msg,n+12+size,result);
    if (ok) memcpy(out,result,16);
    mbedtls_platform_zeroize(result,sizeof result);
    return ok;
}

bool cqv_wifi_ack(const uint8_t cap[16],const uint8_t nonce[12],const uint8_t tag[16],uint8_t out[16]) {
    return proof(cap,"cqv-wifi-ack-v1",nonce,tag,16,out);
}

bool cqv_wifi_challenge(const uint8_t cap[16],const uint8_t client[12],const uint8_t device[12],uint8_t out[16]) {
    return proof(cap,"cqv-wifi-begin-v1",client,device,12,out);
}
