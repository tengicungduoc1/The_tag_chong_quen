#include "cqv_modem.h"
#include <inttypes.h>
#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#if __has_include("cqv_site.h")
#include "cqv_site.h" // Local public deployment settings, not a credential.
#endif
#ifndef CQV_SITE_URL
#ifdef CQV_BUILD_URL
#define CQV_SITE_URL CQV_BUILD_URL
#else
#define CQV_SITE_URL ""
#endif
#endif
#ifndef CQV_SITE_CA
#define CQV_SITE_CA ""
#endif
#ifndef CQV_SITE_APN
#define CQV_SITE_APN ""
#endif
#ifndef CQV_SITE_TLS_HOSTNAME_CHECKED
#define CQV_SITE_TLS_HOSTNAME_CHECKED 0
#endif
#ifndef CQV_SITE_RX_SLEEP
#define CQV_SITE_RX_SLEEP 0
#endif

#if CQV_MODEM_DEBUG
// Log only named stages and validated numbers, never raw UART bytes or coordinates.
#define DIAG(fmt,...) do { printf("CQVDBG ms=%" PRIu64 " " fmt "\n",cqv_at_ms(),__VA_ARGS__); fflush(stdout); } while (0)
#else
#define DIAG(...) ((void)0)
#endif

#ifdef ESP_PLATFORM
#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#define MODEM_UART UART_NUM_1
static bool cqv_at_open(void) {
    const uart_config_t config={.baud_rate=115200,.data_bits=UART_DATA_8_BITS,
        .parity=UART_PARITY_DISABLE,.stop_bits=UART_STOP_BITS_1,
        .flow_ctrl=UART_HW_FLOWCTRL_DISABLE,.source_clk=UART_SCLK_DEFAULT};
    return uart_param_config(MODEM_UART,&config)==ESP_OK &&
        uart_set_pin(MODEM_UART,GPIO_NUM_7,GPIO_NUM_10,UART_PIN_NO_CHANGE,UART_PIN_NO_CHANGE)==ESP_OK &&
        uart_driver_install(MODEM_UART,2048,0,0,NULL,0)==ESP_OK;
}
static uint64_t cqv_at_ms(void) { return (uint64_t)esp_timer_get_time()/1000; }
static void cqv_at_delay(unsigned ms) { vTaskDelay(pdMS_TO_TICKS(ms)+1); }
static int cqv_at_read(uint8_t *p,unsigned n,unsigned wait) {
    return uart_read_bytes(MODEM_UART,p,n,pdMS_TO_TICKS(wait)+1);
}
static bool cqv_at_send(const void *p,unsigned n) { return uart_write_bytes(MODEM_UART,p,n)==(int)n; }
#else
extern bool cqv_at_open(void);
extern uint64_t cqv_at_ms(void);
extern void cqv_at_delay(unsigned ms);
extern int cqv_at_read(uint8_t *p,unsigned n,unsigned wait);
extern bool cqv_at_send(const void *p,unsigned n);
#endif

static bool opened, sleep_armed, apn_set;
static uint8_t incoming[128];
static unsigned pos, length;
enum { LINE_MAX_AT=224, QUICK_MS=2500, GNSS_MS=9000 };
typedef enum { LOST, OK, REJECT } result;

#if CQV_MODEM_DEBUG
static const char *outcome(result r) { return r==OK ? "ok" : r==REJECT ? "error" : "timeout"; }
#endif

bool cqv_modem_init(void) { return opened || (opened=cqv_at_open()); }
static uint64_t deadline(unsigned ms) { return cqv_at_ms()+ms; }
static unsigned remaining(uint64_t until) {
    const uint64_t now=cqv_at_ms();
    return until>now ? (unsigned)(until-now) : 0;
}
static int octet(uint64_t until) {
    while (pos==length) {
        unsigned wait=remaining(until);
        if (!wait) return -1;
        const int n=cqv_at_read(incoming,sizeof incoming,wait<80?wait:80);
        if (n<0 || n>(int)sizeof incoming) return -1;
        length=(unsigned)n;
        pos=0;
    }
    return incoming[pos++];
}
static bool line(char out[LINE_MAX_AT],uint64_t until) {
    size_t at=0;
    bool overflow=false;
    int c;
    while ((c=octet(until))>=0) {
        if (c=='\r') continue;
        if (c=='\n') {
            if (!at && !overflow) continue;
            if (!overflow) { out[at]=0; return true; }
            at=0;
            overflow=false;
        } else if (at+1>=LINE_MAX_AT || c<32 || c>126) overflow=true;
        else out[at++]=(char)c;
    }
    return false;
}
static bool starts(const char *s,const char *prefix) { return !strncmp(s,prefix,strlen(prefix)); }
static bool error_line(const char *s) {
    if (!strcmp(s,"ERROR")) return true;
    if (!starts(s,"+CME ERROR:") && !starts(s,"+CMS ERROR:")) return false;
#if CQV_MODEM_DEBUG
    const char *p=s+11;
    while (*p==' ') ++p;
    unsigned code=0,n=0;
    while (*p>='0' && *p<='9' && n<5) { code=code*10+(unsigned)(*p++-'0'); ++n; }
    if (n && !*p) DIAG("%s=%u",s[3]=='E' ? "cme" : "cms",code);
#endif
    return true;
}
static const char *spaces(const char *s) { while (*s==' ') ++s; return s; }
static bool send_cmd(const char *s) {
    char cmd[256];
    const int n=snprintf(cmd,sizeof cmd,"%s\r",s);
    return n>0 && (size_t)n<sizeof cmd && cqv_at_send(cmd,(unsigned)n);
}
static void drain(void) {
    pos=length=0;
    const uint64_t at=deadline(120);
    while (remaining(at) && cqv_at_read(incoming,sizeof incoming,20)>0) {}
}
static result expect(const char *target,uint64_t until) {
    char s[LINE_MAX_AT];
    while (line(s,until)) {
        if (!strcmp(s,target)) return OK;
        if (error_line(s)) return REJECT;
    }
    return LOST;
}
static result command(const char *cmd,unsigned wait) {
    return send_cmd(cmd) ? expect("OK",deadline(wait)) : LOST;
}
static result field(const char *cmd,const char *wanted,char out[LINE_MAX_AT],unsigned wait) {
    if (!send_cmd(cmd)) return LOST;
    char s[LINE_MAX_AT];
    out[0]=0;
    const uint64_t until=deadline(wait);
    bool data_next=false;
    while (line(s,until)) {
        if (error_line(s)) return REJECT;
        if (!strcmp(s,"OK")) return (out[0] || data_next) ? OK : LOST;
        if (starts(s,wanted)) {
            const char *value=spaces(s+strlen(wanted));
            memcpy(out,value,strlen(value)+1);
            // Some revisions put the GNSS fields on a separate line, possibly after a URC.
            data_next=!out[0] && !strcmp(wanted,"+CGNSSINFO:");
        } else if (data_next && (s[0]==',' || (s[0]>='0' && s[0]<='9')) && strchr(s,',')) {
            memcpy(out,s,strlen(s)+1);
            data_next=false;
        }
    }
    return LOST;
}
static bool wake(void) {
    if (!cqv_modem_init()) return false;
    drain();
    for (unsigned i=0;i<3;i++) {
        if (command("AT",1200)==OK) {
            sleep_armed=false;
            return command("ATE0",QUICK_MS)==OK;
        }
        cqv_at_delay(250);
    }
    return false;
}
static bool digit(char c) { return c>='0' && c<='9'; }
static unsigned pair(const char *s) { return (unsigned)(s[0]-'0')*10+(unsigned)(s[1]-'0'); }
static bool digits(const char *s,unsigned n) {
    for (unsigned i=0;i<n;i++) if (!digit(s[i])) return false;
    return true;
}
static bool number(const char **s,unsigned *out) {
    const char *p=*s;
    if (!digit(*p)) return false;
    unsigned value=0;
    while (digit(*p)) {
        const unsigned d=(unsigned)(*p++-'0');
        if (value>(UINT_MAX-d)/10) return false;
        value=value*10+d;
    }
    *s=p;
    *out=value;
    return true;
}
static bool calendar(unsigned y,unsigned m,unsigned d,unsigned hh,unsigned mm,unsigned ss,int tz,uint32_t *out) {
    static const unsigned months[]={31,28,31,30,31,30,31,31,30,31,30,31};
    if (y<2024 || y>2099 || m<1 || m>12 || d<1 || hh>23 || mm>59 || ss>59) return false;
    if (d>months[m-1]+(m==2 && y%4==0)) return false;
    uint32_t days=d-1;
    for (unsigned i=1970;i<y;i++) days+=365+(i%4==0);
    for (unsigned i=1;i<m;i++) days+=months[i-1]+(i==2 && y%4==0);
    *out=(uint32_t)((int64_t)days*86400+hh*3600+mm*60+ss-tz*900);
    return true;
}
static bool clock_time(uint32_t *utc) {
    char s[LINE_MAX_AT];
    if (field("AT+CCLK?","+CCLK:",s,QUICK_MS)!=OK || strlen(s)!=22 || s[0]!='"' || s[21]!='"' ||
        s[3]!='/' || s[6]!='/' || s[9]!=',' || s[12]!=':' || s[15]!=':' || (s[18]!='+' && s[18]!='-') ||
        !digits(s+1,2) || !digits(s+4,2) || !digits(s+7,2) || !digits(s+10,2) ||
        !digits(s+13,2) || !digits(s+16,2) || !digits(s+19,2) || pair(s+19)>56) return false;
    const int offset=(s[18]=='-'?-1:1)*(int)pair(s+19);
    return calendar(2000+pair(s+1),pair(s+4),pair(s+7),pair(s+10),pair(s+13),pair(s+16),offset,utc);
}
static bool alnum(char c) { return digit(c) || (c>='a' && c<='z') || (c>='A' && c<='Z'); }
static bool at_name(const char *s,size_t low,size_t high) {
    if (strlen(s)<low || strlen(s)>high) return false;
    for (;*s;s++) if (!alnum(*s) && *s!='.' && *s!='-' && *s!='_') return false;
    return true;
}
static bool https_url(void) {
    static const char base[]="https://", path[]="/functions/v1/cq-vehicle";
    const char *s=CQV_SITE_URL;
    const size_t len=strlen(s);
    if (len<sizeof base+sizeof path+2 || len>180 || strncmp(s,base,sizeof base-1)) return false;
    s+=sizeof base-1;
    const char *first=s;
    for (;*s && *s!='/';s++) if (!alnum(*s) && *s!='.' && *s!='-') return false;
    return (size_t)(s-first)>3 && memchr(first,'.',(size_t)(s-first)) && alnum(*first) &&
        alnum(s[-1]) && !strcmp(s,path);
}
const char *cqv_modem_endpoint(void) { return https_url() ? CQV_SITE_URL : NULL; }
static bool lte(void) {
    char s[LINE_MAX_AT];
    const result pin=field("AT+CPIN?","+CPIN:",s,QUICK_MS);
    const bool ready=pin==OK && !strcmp(s,"READY");
    DIAG("AT+CPIN? result=%s",ready ? "ready" : pin==OK ? "not-ready" : outcome(pin));
    if (!ready) return false;
    if (!apn_set && CQV_SITE_APN[0]) {
        if (!at_name(CQV_SITE_APN,1,63)) return false;
        char cmd[108];
        snprintf(cmd,sizeof cmd,"AT+CGDCONT=1,\"IP\",\"%s\"",CQV_SITE_APN);
        if (command(cmd,QUICK_MS)!=OK) return false;
        apn_set=true;
    }
    if (field("AT+CTZU?","+CTZU:",s,QUICK_MS)==OK && strcmp(s,"1")) (void)command("AT+CTZU=1",QUICK_MS);
    const uint64_t until=deadline(24000);
#if CQV_MODEM_DEBUG
    unsigned last=UINT_MAX;
#endif
    do {
        if (field("AT+CEREG?","+CEREG:",s,QUICK_MS)==OK) {
            unsigned mode, state;
            const char *p=s;
            if (number(&p,&mode) && mode<=5 && *p==',' && (++p,number(&p,&state)) && (!*p || *p==',')) {
#if CQV_MODEM_DEBUG
                if (state<=10 && state!=last) { DIAG("AT+CEREG? stat=%u",state); last=state; }
#endif
                if (state==1 || state==5) return true;
                if (state==3) return false;
            }
        }
        cqv_at_delay(1000);
    } while (remaining(until));
    DIAG("AT+CEREG? result=%s","not-registered");
    return false;
}
#if CQV_MODEM_DEBUG
static int pdp1_state(void) {
    if (!send_cmd("AT+CGACT?")) return -1;
    char s[LINE_MAX_AT];
    const uint64_t until=deadline(QUICK_MS);
    int active=-1;
    while (line(s,until)) {
        if (error_line(s)) break;
        if (!strcmp(s,"OK")) { DIAG("AT+CGACT? cid=1 active=%d",active); return active; }
        if (!starts(s,"+CGACT:")) continue;
        const char *p=spaces(s+7);
        unsigned cid,state;
        if (number(&p,&cid) && cid==1 && *p==',' && (++p,number(&p,&state)) && state<=1 && !*p) active=(int)state;
    }
    DIAG("AT+CGACT? result=%s","unavailable");
    return -1;
}
static void assist_gnss(void) {
    if (!lte()) { DIAG("A-GPS skipped=%s","SIM-or-LTE"); return; }
    const int pdp=pdp1_state();
    if (pdp==0) {
        const result activate=command("AT+CGACT=1,1",GNSS_MS);
        DIAG("AT+CGACT=1,1 result=%s",outcome(activate));
        if (activate!=OK || pdp1_state()!=1) { DIAG("A-GPS skipped=%s","PDP"); return; }
    } else if (pdp!=1) { DIAG("A-GPS skipped=%s","PDP-unknown"); return; }
    DIAG("TX %s","AT+CAGPS");
    if (!send_cmd("AT+CAGPS")) { DIAG("AT+CAGPS result=%s","uart-write"); return; }
    char s[LINE_MAX_AT];
    const uint64_t until=deadline(GNSS_MS);
    bool ack=false;
    while (line(s,until)) {
        if (!strcmp(s,"OK")) { ack=true; DIAG("AT+CAGPS ack=%s","ok"); continue; }
        if (ack && !strcmp(s,"+AGPS: success.")) { DIAG("AT+CAGPS result=%s","downloaded"); return; }
        if (ack && starts(s,"+AGPS:")) {
            unsigned code;
            const char *p=spaces(s+6);
            if (number(&p,&code) && code>=101 && code<=105 && (!*p || !strcmp(p,"."))) {
                DIAG("AT+CAGPS agps_error=%u",code); return;
            }
        }
        if (error_line(s)) { DIAG("AT+CAGPS result=%s","error"); return; }
    }
    DIAG("AT+CAGPS result=%s","timeout");
}
#endif
static bool tls(void) {
    char ca[150];
    snprintf(ca,sizeof ca,"AT+CSSLCFG=\"cacert\",0,\"%s\"",CQV_SITE_CA);
    uint32_t utc;
    // Fail closed if time is unavailable. SNI selects the virtual host; it does not itself verify the name.
    return clock_time(&utc) && command("AT+CSSLCFG=\"sslversion\",0,3",QUICK_MS)==OK &&
        command("AT+CSSLCFG=\"authmode\",0,1",QUICK_MS)==OK &&
        command("AT+CSSLCFG=\"ignorelocaltime\",0,0",QUICK_MS)==OK &&
        command("AT+CSSLCFG=\"enableSNI\",0,1",QUICK_MS)==OK && command(ca,QUICK_MS)==OK &&
        command("AT+CSSLCFG=\"negotiatetime\",0,20",QUICK_MS)==OK;
}
static bool http_get_body(char out[CQV_MODEM_REPLY_MAX],unsigned n) {
    char s[LINE_MAX_AT];
    snprintf(s,sizeof s,"AT+HTTPREAD=0,%u",n);
    if (!send_cmd(s)) return false;
    const uint64_t until=deadline(6000);
    while (line(s,until)) {
        if (error_line(s)) return false;
        if (!starts(s,"+HTTPREAD:")) continue;
        const char *p=spaces(s+10);
        unsigned count;
        if (!number(&p,&count) || *p || count!=n) return false;
        for (unsigned i=0;i<n;i++) {
            const int c=octet(until);
            if (c<33 || c>126) return false;
            out[i]=(char)c;
        }
        if (!line(s,until) || !starts(s,"+HTTPREAD:") || strcmp(spaces(s+10),"0")) return false;
        out[n]=0;
        return true;
    }
    return false;
}
static bool http_send(const char *json,unsigned n,char out[CQV_MODEM_REPLY_MAX],unsigned *status) {
    char cmd[224];
    snprintf(cmd,sizeof cmd,"AT+HTTPPARA=\"URL\",\"%s\"",CQV_SITE_URL);
    if (command(cmd,QUICK_MS)!=OK || command("AT+HTTPPARA=\"SSLCFG\",0",QUICK_MS)!=OK ||
        command("AT+HTTPPARA=\"CONNECTTO\",20",QUICK_MS)!=OK || command("AT+HTTPPARA=\"RECVTO\",8",QUICK_MS)!=OK ||
        command("AT+HTTPPARA=\"CONTENT\",\"application/json\"",QUICK_MS)!=OK) return false;
    snprintf(cmd,sizeof cmd,"AT+HTTPDATA=%u,10",n);
    if (!send_cmd(cmd) || expect("DOWNLOAD",deadline(QUICK_MS))!=OK ||
        !cqv_at_send(json,n) || expect("OK",deadline(10000))!=OK ||
        command("AT+HTTPACTION=1",QUICK_MS)!=OK) return false;
    const uint64_t until=deadline(34000);
    while (line(cmd,until)) {
        if (error_line(cmd)) return false;
        if (!starts(cmd,"+HTTPACTION:")) continue;
        const char *p=spaces(cmd+12);
        unsigned method, code, size;
        if (!number(&p,&method) || *p++!=',' || !number(&p,&code) || *p++!=',' ||
            !number(&p,&size) || *p || method!=1 || code<100 || code>599) return false;
        if (code==200 && (!size || size>=CQV_MODEM_REPLY_MAX || !http_get_body(out,size))) return false;
        if (code==204 && size!=0) return false;
        *status=code;
        return true;
    }
    return false;
}
bool cqv_modem_post(const char *json,char response[CQV_MODEM_REPLY_MAX],unsigned *status) {
    *status=0;
    response[0]=0;
    const size_t n=json?strlen(json):0;
    if (!n || n>512 || !CQV_SITE_TLS_HOSTNAME_CHECKED || !https_url() || !at_name(CQV_SITE_CA,5,108) ||
        !wake() || !lte() || !tls()) return false;
    // Terminate a prior interrupted HTTP session before starting another transaction.
    if (command("AT+HTTPTERM",5000)==LOST) return false;
    const bool ok=command("AT+HTTPINIT",26000)==OK && http_send(json,(unsigned)n,response,status);
    (void)command("AT+HTTPTERM",6000);
    if (!ok) response[0]=0;
    return ok;
}
static bool coordinate(const char *s,const char *hem,unsigned degree_digits,bool latitude,int32_t *out) {
    if (!digits(s,degree_digits+2) || hem[0]==0 || hem[1]!=0) return false;
    if (latitude ? (*hem!='N' && *hem!='S') : (*hem!='E' && *hem!='W')) return false;
    unsigned deg=0;
    for (unsigned i=0;i<degree_digits;i++) deg=deg*10+(unsigned)(s[i]-'0');
    const unsigned minute=pair(s+degree_digits);
    s+=degree_digits+2;
    if (*s++!='.' || !digit(*s) || minute>59) return false;
    unsigned fraction=0, count=0;
    for (;digit(*s) && count<7;s++,count++) fraction=fraction*10+(unsigned)(*s-'0');
    if (*s) return false;
    for (;count<7;count++) fraction*=10;
    const unsigned limit=latitude?90:180;
    if (deg>limit || (deg==limit && (minute || fraction))) return false;
    *out=(int32_t)(deg*10000000u+(minute*10000000u+fraction+30)/60);
    if (*hem=='S' || *hem=='W') *out=-*out;
    return true;
}
static bool parse_fix(char *s,cqv_fix *out) {
    const char *f[16];
    unsigned n=0;
    do {
        if (n>=sizeof f/sizeof f[0]) return false;
        f[n++]=s;
        s=strchr(s,',');
        if (s) *s++=0;
    } while(s);
    if ((n!=16 && n!=15) || (strcmp(f[0],"2") && strcmp(f[0],"3"))) return false;
    const unsigned at=n-12;
    const char *date=f[at+4],*time=f[at+5];
    if (strlen(date)!=6 || strlen(time)<6 || !digits(date,6) || !digits(time,6)) return false;
    if (time[6]) {
        const char *p=time+6;
        if (*p++!='.' || !digit(*p)) return false;
        while (digit(*p)) ++p;
        if (*p) return false;
    }
    cqv_fix fix;
    if (!coordinate(f[at],f[at+1],2,true,&fix.lat_e7) || !coordinate(f[at+2],f[at+3],3,false,&fix.lng_e7) ||
        !calendar(2000+pair(date+4),pair(date+2),pair(date),pair(time),pair(time+2),pair(time+4),0,&fix.utc)) return false;
    *out=fix;
    return true;
}
cqv_fix_result cqv_modem_fix(cqv_fix *fix,unsigned wait_s) {
    *fix=(cqv_fix){0};
    if (!wait_s) return CQV_FIX_NONE;
    const bool awake=wake();
    DIAG("AT / ATE0 result=%s",awake ? "ok" : "uart-failed");
    if (!awake) return CQV_FIX_NONE;
#if CQV_MODEM_DEBUG
    (void)command("AT+CMEE=1",QUICK_MS);
    char radio[LINE_MAX_AT];
    const result csq=field("AT+CSQ","+CSQ:",radio,QUICK_MS);
    const char *p=radio;
    unsigned rssi,ber;
    if (csq==OK && number(&p,&rssi) && *p==',' && (++p,number(&p,&ber)) && !*p &&
        (rssi<=31 || rssi==99) && (ber<=7 || ber==99)) DIAG("AT+CSQ rssi=%u ber=%u",rssi,ber);
    else DIAG("AT+CSQ result=%s",csq==OK ? "invalid" : outcome(csq));
#endif
    const result supported=command("AT+CGNSSPWR=?",QUICK_MS);
    DIAG("AT+CGNSSPWR=? result=%s",outcome(supported));
    if (supported==REJECT) return CQV_FIX_UNSUPPORTED;
    if (supported!=OK) return CQV_FIX_NONE;
    char s[LINE_MAX_AT];
    bool ack=false, ready_urc=false;
    if (send_cmd("AT+CGNSSPWR=1")) {
        const uint64_t until=deadline(GNSS_MS);
        while (line(s,until)) {
            if (!strcmp(s,"+CGNSSPWR: READY!")) ready_urc=true;
            else if (!strcmp(s,"OK")) { ack=true; break; }
            else if (error_line(s)) break;
        }
    }
    bool ready=false;
    if (ack) {
        ready_urc=ready_urc || expect("+CGNSSPWR: READY!",deadline(GNSS_MS))==OK;
        ready=ready_urc || (field("AT+CGNSSPWR?","+CGNSSPWR:",s,QUICK_MS)==OK && s[0]=='1' && (s[1]==',' || !s[1]));
    }
    DIAG("AT+CGNSSPWR=1 ack=%u ready=%s",(unsigned)ack,ack && ready_urc ? "urc" : ready ? "power-query" : "no");
#if CQV_MODEM_DEBUG
    if (ack && ready_urc) assist_gnss();
    else if (ready) DIAG("A-GPS skipped=%s","no-READY-URC");
#endif
    const unsigned max_wait=CQV_MODEM_DEBUG ? 300u : 120u;
    const uint64_t until=deadline((wait_s>max_wait?max_wait:wait_s)*1000);
    uint32_t utc;
    uint64_t at=cqv_at_ms();
    const bool have_time=ready && clock_time(&utc);
    if (ready) DIAG("AT+CCLK? valid=%u",(unsigned)have_time);
    cqv_fix_result result_value=CQV_FIX_NONE;
#if CQV_MODEM_DEBUG
    uint64_t progress_at=0;
    const char *last_result="";
#endif
    while (ready && remaining(until)) {
        const unsigned left=remaining(until);
        cqv_fix got;
        const result read=field("AT+CGNSSINFO","+CGNSSINFO:",s,left<GNSS_MS?left:GNSS_MS);
#if CQV_MODEM_DEBUG
        const unsigned mode=read==OK && (s[0]=='2' || s[0]=='3') && s[1]==',' ? (unsigned)(s[0]-'0') : 0;
#endif
        const bool parsed=read==OK && parse_fix(s,&got);
        const int64_t age=parsed && have_time ? (int64_t)utc+(int64_t)((cqv_at_ms()-at)/1000)-got.utc : 0;
        if (parsed && age>= -15 && age<=45) {
            DIAG("AT+CGNSSINFO result=fix mode=%u utc=%" PRIu32 " clock_checked=%u",mode,got.utc,(unsigned)have_time);
            *fix=got;
            result_value=CQV_FIX_OK;
            break;
        }
#if CQV_MODEM_DEBUG
        const char *diag=parsed ? "stale" : read!=OK ? outcome(read) : mode ? "bad-format" : s[0] ? "invalid" : "no-fix";
        if (strcmp(last_result,diag) || cqv_at_ms()>=progress_at) {
            if (parsed) DIAG("AT+CGNSSINFO result=%s age_s=%" PRId64,diag,age);
            else DIAG("AT+CGNSSINFO result=%s mode=%u",diag,mode);
            last_result=diag;
            progress_at=deadline(5000);
        }
#endif
        const unsigned pause=CQV_MODEM_DEBUG ? 2000u : 500u;
        const unsigned left_after=remaining(until);
        if (left_after) cqv_at_delay(left_after<pause?left_after:pause);
    }
    const result off=command("AT+CGNSSPWR=0",GNSS_MS);
    DIAG("AT+CGNSSPWR=0 result=%s fix=%s",outcome(off),result_value==CQV_FIX_OK ? "yes" : "no");
    (void)off;
    return result_value;
}
uint16_t cqv_modem_battery(void) {
    char s[LINE_MAX_AT];
    if (!wake() || field("AT+CBC","+CBC:",s,QUICK_MS)!=OK) return 0;
    const char *p=s;
    unsigned v, fraction=0, n=0;
    if (!number(&p,&v) || v>5) return 0;
    if (*p=='.') {
        ++p;
        for (;digit(*p) && n<3;n++) fraction=fraction*10+(unsigned)(*p++-'0');
        if (!n) return 0;
    }
    for (;n<3;n++) fraction*=10;
    const unsigned mv=v*1000+fraction;
    return (*p=='V' && !p[1] && mv>=2500 && mv<=4500) ? (uint16_t)mv : 0;
}
void cqv_modem_idle(void) {
    // ponytail: RX sleep is opt-in, only after testing CSCLK=2 on this modem revision.
    if (opened && CQV_SITE_RX_SLEEP && !sleep_armed) sleep_armed=command("AT+CSCLK=2",QUICK_MS)==OK;
}
