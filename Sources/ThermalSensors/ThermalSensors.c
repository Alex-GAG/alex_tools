#include "ThermalSensors.h"
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <string.h>

// AppleSMC's read-only IOConnectCallStructMethod message. Reserved fields are zero.
struct SensorMessage {
    uint32_t key;
    uint8_t reserved[24];
    uint32_t size;
    uint32_t type;
    uint8_t attributes;
    uint8_t alignment[3];
    uint8_t result;
    uint8_t status;
    uint8_t command;
    uint8_t padding;
    uint32_t index;
    uint8_t payload[32];
};
_Static_assert(sizeof(struct SensorMessage) == 80, "Unexpected AppleSMC message layout");

static int sendMessage(uint32_t connection, struct SensorMessage *input, struct SensorMessage *reply) {
    memset(reply, 0, sizeof(*reply));
    size_t outputSize = sizeof(*reply);
    return IOConnectCallStructMethod(connection, 2, input, sizeof(*input), reply, &outputSize) == KERN_SUCCESS
        && outputSize == sizeof(*reply) && reply->result == 0;
}

uint32_t ATThermalOpen(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t connection = 0;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? connection : 0;
}

void ATThermalClose(uint32_t connection) {
    if (connection) IOServiceClose(connection);
}

static int describeKey(uint32_t connection, uint32_t key, ATTemperatureSensor *sensor) {
    struct SensorMessage input = { .key = key, .command = 9 };
    struct SensorMessage response;
    if (!sendMessage(connection, &input, &response) || response.size > sizeof(response.payload)) return 0;
    *sensor = (ATTemperatureSensor){ .key = key, .size = response.size, .type = response.type };
    return 1;
}

static int readSensor(uint32_t connection, ATTemperatureSensor sensor, struct SensorMessage *response) {
    struct SensorMessage input = { .key = sensor.key, .size = sensor.size, .command = 5 };
    return sendMessage(connection, &input, response);
}

size_t ATThermalKeys(uint32_t connection, uint32_t *keys, size_t capacity) {
    struct SensorMessage response;
    ATTemperatureSensor keyCount;
    if (!describeKey(connection, 0x234b4559, &keyCount) || keyCount.size != 4 ||
        !readSensor(connection, keyCount, &response)) return 0; // #KEY
    uint32_t count = ((uint32_t)response.payload[0] << 24) | ((uint32_t)response.payload[1] << 16)
                   | ((uint32_t)response.payload[2] << 8) | response.payload[3];
    size_t used = 0;
    for (uint32_t index = 0; index < count && index < 65536 && used < capacity; index++) {
        struct SensorMessage input = { .command = 8, .index = index };
        if (sendMessage(connection, &input, &response) && (response.key >> 24) == 'T') keys[used++] = response.key;
    }
    return used;
}

int ATThermalDescribe(uint32_t connection, uint32_t key, ATTemperatureSensor *sensor) {
    if (!describeKey(connection, key, sensor)) return 0;
    return (sensor->type == 0x666c7420 && sensor->size == 4) ||
           (sensor->type == 0x73703738 && sensor->size == 2);
}

double ATThermalRead(uint32_t connection, ATTemperatureSensor sensor) {
    struct SensorMessage response;
    if (!readSensor(connection, sensor, &response)) return NAN;
    if (sensor.type == 0x666c7420) { // flt: native float
        float reading;
        memcpy(&reading, response.payload, sizeof(reading));
        return reading;
    }
    if (sensor.type == 0x73703738) { // sp78: signed 8-bit fraction
        int16_t reading = (int16_t)((response.payload[0] << 8) | response.payload[1]);
        return reading / 256.0;
    }
    return NAN;
}
