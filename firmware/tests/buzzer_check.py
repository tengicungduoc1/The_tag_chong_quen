"""Run the real buzzer startup/command/tick code with an LEDC/GPIO test double."""
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

source = (Path(__file__).resolve().parents[1] / 'src/main.c').read_text(encoding='utf-8')


def section(pattern):
    match = re.search(pattern, source, re.MULTILINE | re.DOTALL)
    assert match, f'Cannot locate firmware test seam: {pattern}'
    return match.group()


pins = '\n'.join(re.findall(r'^#define (?:BUZZER|LED) [^\n]+', source, re.MULTILINE))
timing = section(r'^enum \{ TICK_MS=.*?\};')
# Extract the actual small audio path, not the unrelated ESP-IDF BLE/I2C app.
audio = source[source.index('\n}\n', source.index('static bool alerting('))+3:
               source.index('static void invalid_window(')]
boot = source.split('void app_main(void) {', 1)[1].split('    const gpio_config_t input=', 1)[0]
find = section(r'^    if \(cmd==CQ4_RING\) \{.*?^    \}')

harness = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#define GPIO_NUM_1 1
#define GPIO_NUM_4 4
#define ESP_LOGE(tag, ...) ((void)(tag))
enum { GPIO_MODE_OUTPUT, ESP_OK=0, ESP_FAIL=-1, LEDC_LOW_SPEED_MODE=0,
       LEDC_TIMER_0=0, LEDC_CHANNEL_0=0, LEDC_TIMER_10_BIT=10, LEDC_USE_XTAL_CLK=7,
       CQ4_RING=0x12 };
typedef int esp_err_t;
typedef struct { uint64_t pin_bit_mask; int mode; } gpio_config_t;
typedef struct { int speed_mode, duty_resolution, timer_num, freq_hz, clk_cfg; } ledc_timer_config_t;
typedef struct { int gpio_num, speed_mode, channel, timer_sel; uint32_t duty; } ledc_channel_config_t;
static const char *TAG="test";
static bool buzzer_ok, sounding, find_ring, group_alert, raw_high, pwm, fail_update;
static uint32_t ring_at, clock_ms, duty;
static int rate, resolution, clock_source, pwm_pin;
static inline bool cq4_ready(void) { return true; }
static inline bool alerting(uint32_t now) { (void)now; return group_alert; }
static inline uint32_t now_ms(void) { return clock_ms; }
static inline const char *esp_err_to_name(esp_err_t e) { (void)e; return "test"; }
static inline esp_err_t gpio_set_level(int pin, int level) {
    if (pin==1) raw_high=level!=0;
    return ESP_OK;
}
static inline esp_err_t gpio_config(const gpio_config_t *cfg) { (void)cfg; return ESP_OK; }
#define ESP_ERROR_CHECK(call) assert((call)==ESP_OK)
static inline esp_err_t ledc_timer_config(const ledc_timer_config_t *cfg) {
    assert(cfg->speed_mode==LEDC_LOW_SPEED_MODE && cfg->timer_num==LEDC_TIMER_0);
    rate=cfg->freq_hz; resolution=cfg->duty_resolution; clock_source=cfg->clk_cfg;
    return ESP_OK;
}
static inline esp_err_t ledc_channel_config(const ledc_channel_config_t *cfg) {
    assert(cfg->speed_mode==LEDC_LOW_SPEED_MODE && cfg->channel==LEDC_CHANNEL_0 && cfg->timer_sel==LEDC_TIMER_0);
    pwm_pin=cfg->gpio_num; duty=cfg->duty; pwm=duty!=0; return ESP_OK;
}
static inline esp_err_t ledc_set_duty(int m, int c, uint32_t next) {
    assert(m==LEDC_LOW_SPEED_MODE && c==LEDC_CHANNEL_0); duty=next; return ESP_OK;
}
static inline esp_err_t ledc_update_duty(int m, int c) {
    assert(m==LEDC_LOW_SPEED_MODE && c==LEDC_CHANNEL_0);
    if (fail_update) return ESP_FAIL;
    pwm=duty!=0; return ESP_OK;
}
static inline esp_err_t ledc_stop(int m, int c, uint32_t idle) {
    assert(m==LEDC_LOW_SPEED_MODE && c==LEDC_CHANNEL_0 && idle==0);
    pwm=false; return ESP_OK;
}
'''
checks = r'''
int main(void) {
    boot_audio();
    uint8_t reply=0;
    if (CQ_VEHICLE) {
        assert(!buzzer_ok && !pwm && !raw_high && rate==0);
        assert(find_command(CQ4_RING,&reply)==0 && reply==0 && !pwm);
        puts("PASS: vehicle holds GPIO1 low, never starts PWM or acknowledges ring");
        return 0;
    }
    assert(buzzer_ok && !pwm && !raw_high);
    clock_ms=UINT32_MAX-2500u;
    assert(find_command(CQ4_RING,&reply)==1 && reply==1);
    assert(pwm && !raw_high && "Find must use PWM, not steady high on GPIO1");
    assert(pwm_pin==1 && rate==4000 && resolution==10 && duty==512 && clock_source==LEDC_USE_XTAL_CLK);
    audio(clock_ms+4999u);
    assert(pwm && !raw_high && "Find must sound for the entire five-second window");
    audio(clock_ms+5000u);
    assert(!pwm && !raw_high && !find_ring);
    group_alert=true;
    audio(620+154);
    assert(pwm);
    audio(620+155);
    assert(!pwm);
    group_alert=false;
    fail_update=true;
    reply=0;
    assert(find_command(CQ4_RING,&reply)==0 && reply==0 && !pwm && !buzzer_ok);
    puts("PASS: GPIO1 PWM 4 kHz / 50%, find 5 s including wrap, idle low, group cadence, no ACK on drive failure");
}
'''
text = (harness + pins + '\n' + timing + audio + '\nstatic void boot_audio(void) {' + boot +
        '\n}\nstatic size_t find_command(uint8_t cmd,uint8_t *out) { const uint32_t now=now_ms();\n' +
        find + '\n    return 0;\n}\n' + checks)
cc = Path(shutil.which('gcc') or 'gcc')
flags = ['-std=c11', '-Wall', '-Wextra', '-Werror']
if os.name == 'nt' and (cc.parent / 'ld.bfd.exe').is_file() and not (cc.parent / 'ld.exe').is_file():
    flags += ['-fuse-ld=bfd', '-B', cc.parent.as_posix() + '/']
with TemporaryDirectory(prefix='cq-buzzer-check-', dir=os.environ.get('TMPDIR')) as folder:
    c = Path(folder) / 'check.c'
    c.write_text(text, encoding='utf-8')
    exe = c.with_suffix('.exe')
    for profile in (0, 1):
        subprocess.run([cc, *flags, f'-DCQ_VEHICLE={profile}', c, '-o', exe], check=True)
        subprocess.run([exe], check=True)
