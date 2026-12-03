#include "cqv_modem.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint64_t now;
static char rx[1000];
static size_t end,start;
static unsigned bytes,post_count,term_count,gnss_stop,entered;
static bool bad_clock,bad_read,no_gnss,reject_ca,wrong_action;
static unsigned agps_calls,gnss_reads,pdp_activations;
static bool gnss_on,sim_ready=true,ready_urc=true,early_ready,pdp_active=true,activate_ok,first_no_fix,layout_urc;
static const char *agps="OK\r\n+AGPS: success.\r\n";
static unsigned sim_status=200;
static const char *gnss="+CGNSSINFO:\r\n2,09,05,00,3113.330650,N,12121.262554,E,131117,091918.0,32.9,0.0,255.0,1.1,0.8,0.7\r\nOK\r\n";
static const char *response="CQV1|1796120283|2|0|00000000000000000000000000000000|5|-|N|0|0";
static void emit(const char *s) {
    if (start==end) start=end=0;
    const size_t n=strlen(s);
    assert(end+n<sizeof rx);
    memcpy(rx+end,s,n);
    end+=n;
}
bool cqv_at_open(void) { ++entered; return true; }
uint64_t cqv_at_ms(void) { return now; }
void cqv_at_delay(unsigned ms) { now+=ms; }
int cqv_at_read(uint8_t *p,unsigned n,unsigned wait) {
    if (end==start) { now+=wait; return 0; }
    if (n>5) n=5; // Deliberately split URCs, lines and response bytes.
    if (n>end-start) n=(unsigned)(end-start);
    memcpy(p,rx+start,n);
    start+=n;
    return (int)n;
}
bool cqv_at_send(const void *p,unsigned n) {
    if (bytes) {
        assert(bytes==n && n==strlen("{\"report\":1}") && !memcmp(p,"{\"report\":1}",n));
        bytes=0;
        emit("\r\nOK\r\n");
        return true;
    }
    char cmd[320];
    assert(n && n<sizeof cmd);
    memcpy(cmd,p,n);
    assert(cmd[n-1]=='\r');
    cmd[n-1]=0;
    if (!strcmp(cmd,"AT+CPIN?")) emit(sim_ready ? "+CPIN: READY\r\nOK\r\n" : "+CPIN: SIM PIN\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CEREG?")) emit("+CEREG: 0,5\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CSQ")) emit("+CSQ: 19,99\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CCLK?")) emit(bad_clock ? "+CCLK: \"00/01/01,00:00:00+00\"\r\nOK\r\n" : "+CCLK: \"26/12/01,17:18:03+28\"\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CTZU?")) emit("+CTZU: 1\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CGACT?")) emit(pdp_active ? "+CGACT: 1,1\r\n+CGACT: 9,0\r\nOK\r\n" : "+CGACT: 1,0\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CGACT=1,1")) {
        ++pdp_activations;
        if (activate_ok) pdp_active=true;
        emit(activate_ok ? "OK\r\n" : "+CME ERROR: 30\r\n");
    }
    else if (!strcmp(cmd,"AT+CGNSSPWR=?")) emit(no_gnss ? "ERROR\r\n" : "+CGNSSPWR: (0,1),(0,1)\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CGNSSPWR=1")) {
        assert(!no_gnss && !gnss_on);
        gnss_on=true;
        gnss_reads=0;
        emit(!ready_urc ? "OK\r\n" : early_ready ? "+CGNSSPWR: READY!\r\nOK\r\n" : "OK\r\n+CGNSSPWR: READY!\r\n");
    } else if (!strcmp(cmd,"AT+CGNSSPWR?")) emit("+CGNSSPWR: 1,0\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CGNSSPWR=0")) { ++gnss_stop; gnss_on=false; emit("OK\r\n"); }
    else if (!strcmp(cmd,"AT+CAGPS")) {
        assert(gnss_on && ready_urc && sim_ready && pdp_active);
        ++agps_calls;
        emit(agps);
    } else if (!strcmp(cmd,"AT+CGNSSINFO")) {
        assert(gnss_on);
        ++gnss_reads;
        if (first_no_fix && gnss_reads==1) emit("+CGNSSINFO:,,,,,,,,,,,,,,,\r\nOK\r\n");
        else if (layout_urc) {
            emit("+CGNSSINFO:\r\n+CEREG: 5\r\n+PRIVATE: UART_FIXTURE_MUST_NOT_LEAK\r\n");
            const char *body=strstr(gnss,"\r\n");
            assert(body);
            emit(body+2);
        } else emit(gnss);
    }
    else if (!strcmp(cmd,"AT+CBC")) emit("+CBC: 3.749V\r\nOK\r\n");
    else if (!strcmp(cmd,"AT+CSSLCFG=\"cacert\",0,\"cqv-ca.pem\"")) emit(reject_ca ? "ERROR\r\n" : "OK\r\n");
    else if (sscanf(cmd,"AT+HTTPDATA=%u,10",&bytes)==1) emit("\r\nDOWNLOAD\r\n");
    else if (!strcmp(cmd,"AT+HTTPACTION=1")) {
        char action[100];
        snprintf(action,sizeof action,"OK\r\n+CEREG: 5\r\n+HTTPACTION: %d,%u,%u\r\n",wrong_action?0:1,sim_status,sim_status==200?(unsigned)strlen(response):0);
        ++post_count;
        emit(action);
    } else if (!strncmp(cmd,"AT+HTTPREAD=0,",14)) {
        char line[40];
        snprintf(line,sizeof line,"OK\r\n+HTTPREAD: %u\r\n",(unsigned)strlen(response));
        emit(line);
        emit(response);
        if (!bad_read) emit("\r\n+HTTPREAD: 0\r\n");
    } else if (!strcmp(cmd,"AT+HTTPTERM")) { ++term_count; emit("OK\r\n"); }
    else emit("OK\r\n");
    return true;
}

int main(void) {
    char body[CQV_MODEM_REPLY_MAX];
    unsigned code;
    assert(cqv_modem_init() && cqv_modem_init() && entered==1);
    assert(cqv_modem_battery()==3749);
    assert(cqv_modem_post("{\"report\":1}",body,&code) && code==200 && !strcmp(body,response) && post_count==1);
    assert(term_count>=1);
    sim_status=204;
    assert(cqv_modem_post("{\"report\":1}",body,&code) && code==204 && !*body && post_count==2);
    wrong_action=true;
    assert(!cqv_modem_post("{\"report\":1}",body,&code) && !*body && post_count==3);
    wrong_action=false;
    bad_clock=true;
    assert(!cqv_modem_post("{\"report\":1}",body,&code) && post_count==3);
    bad_clock=false;
    reject_ca=true;
    assert(!cqv_modem_post("{\"report\":1}",body,&code) && post_count==3);
    reject_ca=false;
    bad_read=true;
    sim_status=200;
    assert(!cqv_modem_post("{\"report\":1}",body,&code) && !*body && post_count==4);
    cqv_fix fix;
    // Keep the manual's old coordinates, with a live date and matching modem UTC for stale-fix guard.
    gnss="+CGNSSINFO:\r\n2,09,05,00,3113.330650,S,12121.262554,W,011226,101803.0,32.9,0.0,255.0,1.1,0.8,0.7\r\nOK\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && gnss_stop==1);
    assert(fix.lat_e7==-312221775 && fix.lng_e7==-1213543759 && fix.utc==1796120283u);
#if CQV_MODEM_DEBUG
    assert(agps_calls==1); /* A-GPS request must run in the real fix path. */
    agps="OK\r\n+AGPS: 105.\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==2);
    agps="OK\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==3);
    sim_ready=false;
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==3);
    sim_ready=true;
    pdp_active=false;
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==3 && pdp_activations==1);
    activate_ok=early_ready=true;
    agps="OK\r\n+AGPS: success.\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==4 && pdp_activations==2);
    early_ready=false;
    ready_urc=false;
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_OK && agps_calls==4);
    ready_urc=true;
    first_no_fix=layout_urc=true;
    assert(cqv_modem_fix(&fix,15)==CQV_FIX_OK && agps_calls==5 && gnss_reads==2);
    first_no_fix=layout_urc=false;
    gnss_stop=1;
#else
    assert(agps_calls==0);
#endif
    gnss="+CGNSSINFO: 3,09,,00,3160.000000,N,12121.262554,E,011226,101803.0,0,0,0,0,0,0\r\nOK\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_NONE && gnss_stop==2 && fix.utc==0);
    gnss="+CGNSSINFO:,,,,,,,,,,,,,,,\r\nOK\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_NONE && gnss_stop==3 && fix.utc==0);
    gnss="+CGNSSINFO: 3,09,05,00,3113.330650,N,12121.262554,E,011226,101603.0,32.9,0.0,255.0,1.1,0.8,0.7\r\nOK\r\n";
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_NONE && gnss_stop==4 && fix.utc==0);
    no_gnss=true;
    assert(cqv_modem_fix(&fix,1)==CQV_FIX_UNSUPPORTED && gnss_stop==4);
#if CQV_MODEM_DEBUG
    no_gnss=false;
    gnss="+CGNSSINFO:,,,,,,,,,,,,,,,\r\nOK\r\n";
    const uint64_t begun=now;
    assert(cqv_modem_fix(&fix,300)==CQV_FIX_NONE && !gnss_on && now-begun>=300000 && now-begun<335000);
#endif
    puts("CQV modem: HTTPS raw length/URC/CA/clock and GNSS signed ddmm/no fix/wrong fields/stale OK");
}
