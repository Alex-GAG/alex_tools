#ifndef ALEXTOOLS_THERMAL_SENSORS_H
#define ALEXTOOLS_THERMAL_SENSORS_H

#include <stddef.h>
#include <stdint.h>

uint32_t ATThermalOpen(void);
void ATThermalClose(uint32_t connection);
size_t ATThermalKeys(uint32_t connection, uint32_t *keys, size_t capacity);

typedef struct {
    uint32_t key;
    uint32_t size;
    uint32_t type;
} ATTemperatureSensor;

int ATThermalDescribe(uint32_t connection, uint32_t key, ATTemperatureSensor *sensor);
double ATThermalRead(uint32_t connection, ATTemperatureSensor sensor);

typedef struct ATGPUSampler ATGPUSampler;
ATGPUSampler *ATGPUOpen(void);
void ATGPUClose(ATGPUSampler *sampler);
// Percentage of the sampling interval spent active, or -1 if unavailable.
double ATGPUSample(ATGPUSampler *sampler);

#endif
