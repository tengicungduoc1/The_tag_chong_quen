#pragma once
#include <stdbool.h>
#include <stdint.h>

/* Called from NimBLE host, except start (before creating NimBLE task). */
void cqv_runtime_start(void);
void cqv_runtime_tick(uint32_t now,bool sensor_ok,bool moving);
bool cqv_runtime_seeking(void);
void cqv_runtime_beacon(const uint8_t data[17],uint32_t now);
void cqv_runtime_window(uint32_t now,bool valid);
