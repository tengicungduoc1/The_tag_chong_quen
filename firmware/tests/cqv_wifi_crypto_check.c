#include "cqv_wifi_storage.h"
#include "psa/crypto.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void from_hex(uint8_t *out,const char *hex) {
    while (*hex) {
        unsigned byte;
        assert(sscanf(hex,"%2x",&byte)==1);
        *out++=(uint8_t)byte;
        hex+=2;
    }
}
int main(void) {
    assert(psa_crypto_init()==PSA_SUCCESS);
    const uint8_t cap[16]={1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
    cqv_wifi_saved record={.generation=1};
    // Independent Node crypto vector for Android/ESP wire compatibility.
    from_hex(record.sealed,"112233445566778899aabbcc"
        "c6d6d27d51fd2af936e00f424132c731ffaf361c2dd6d5d89b00c28ceb4b3b0c721"
        "b0a8ba8e6f991167b2d9ae4a8fef2dbe44100e65b82d58347a2143eecaaeeea70"
        "c095e26c3690a78dbed5f5513ac5a65920116507b7b3187109f39a9a3fc9bf4ad"
        "67bc208651510df0c15285dd6d80a");
    uint8_t plain[97],ack[16],expected[16],wrong[16]={2};
    assert(cqv_wifi_open(&record,cap,plain));
    assert(plain[0]==6 && plain[1]==8 && !memcmp(plain+2,"Lab-24",6) && !memcmp(plain+34,"pass1234",8));
    assert(cqv_wifi_ack(cap,record.sealed,record.sealed+12+97,ack));
    from_hex(expected,"ac1e8c7d54a6bd05ec73173c5a795153");
    assert(!memcmp(ack,expected,sizeof ack));
    uint8_t client[12]={1,2,3,4,5,6,7,8,9,10,11,12};
    assert(cqv_wifi_challenge(cap,client,record.sealed,ack));
    from_hex(expected,"89c07ed7b219625900e9bb6a54fe8c6b");
    assert(!memcmp(ack,expected,sizeof ack));
    client[0]^=1;
    assert(cqv_wifi_challenge(cap,client,record.sealed,ack) && memcmp(ack,expected,sizeof ack));
    assert(!cqv_wifi_open(&record,wrong,plain));
    record.sealed[26]^=1;
    assert(!cqv_wifi_open(&record,cap,plain));
    uint8_t bad[97]={1,8,'x'};
    memcpy(bad+34,"test1234",8);
    assert(cqv_wifi_settings_valid(bad));
    bad[3]=1;
    assert(!cqv_wifi_settings_valid(bad));
    bad[3]=0; bad[34]=0x7f;
    assert(!cqv_wifi_settings_valid(bad));
    memset(bad,0,sizeof bad);
    assert(cqv_wifi_settings_valid(bad));
    bad[1]=8;
    assert(!cqv_wifi_settings_valid(bad));
    puts("Wi-Fi AES-GCM, authenticated receipt, padding and clear PASS");
}
