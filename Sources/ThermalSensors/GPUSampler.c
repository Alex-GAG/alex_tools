#include "ThermalSensors.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdlib.h>

struct ATGPUSampler {
    void *library;
    CFTypeRef subscription;
    CFMutableDictionaryRef channels;
    CFDictionaryRef previous;
    CFDictionaryRef (*createSample)(CFTypeRef, CFMutableDictionaryRef, CFTypeRef);
    CFDictionaryRef (*createDelta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
    CFStringRef (*channelName)(CFDictionaryRef);
    int32_t (*stateCount)(CFDictionaryRef);
    CFStringRef (*stateName)(CFDictionaryRef, int32_t);
    int64_t (*stateResidency)(CFDictionaryRef, int32_t);
};

ATGPUSampler *ATGPUOpen(void) {
    ATGPUSampler *sampler = calloc(1, sizeof(*sampler));
    if (!sampler) return NULL;

    // IOReport is optional. If macOS changes it, Swift falls back to IORegistry.
    sampler->library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY);
    if (!sampler->library) goto unavailable;

    CFDictionaryRef (*copyChannels)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t) =
        dlsym(sampler->library, "IOReportCopyChannelsInGroup");
    CFTypeRef (*subscribe)(CFTypeRef, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef) =
        dlsym(sampler->library, "IOReportCreateSubscription");
    sampler->createSample = dlsym(sampler->library, "IOReportCreateSamples");
    sampler->createDelta = dlsym(sampler->library, "IOReportCreateSamplesDelta");
    sampler->channelName = dlsym(sampler->library, "IOReportChannelGetChannelName");
    sampler->stateCount = dlsym(sampler->library, "IOReportStateGetCount");
    sampler->stateName = dlsym(sampler->library, "IOReportStateGetNameForIndex");
    sampler->stateResidency = dlsym(sampler->library, "IOReportStateGetResidency");
    if (!copyChannels || !subscribe || !sampler->createSample || !sampler->createDelta ||
        !sampler->channelName || !sampler->stateCount || !sampler->stateName ||
        !sampler->stateResidency) goto unavailable;

    CFDictionaryRef found = copyChannels(CFSTR("GPU Stats"), CFSTR("GPU Performance States"), 0, 0, 0);
    if (!found) goto unavailable;
    sampler->channels = CFDictionaryCreateMutableCopy(NULL, 0, found);
    CFRelease(found);
    if (!sampler->channels) goto unavailable;

    CFMutableDictionaryRef subscribedChannels = NULL;
    sampler->subscription = subscribe(NULL, sampler->channels, &subscribedChannels, 0, NULL);
    if (subscribedChannels) CFRelease(subscribedChannels);
    if (sampler->subscription) return sampler;

unavailable:
    ATGPUClose(sampler);
    return NULL;
}

void ATGPUClose(ATGPUSampler *sampler) {
    if (!sampler) return;
    if (sampler->previous) CFRelease(sampler->previous);
    if (sampler->subscription) CFRelease(sampler->subscription);
    if (sampler->channels) CFRelease(sampler->channels);
    if (sampler->library) dlclose(sampler->library);
    free(sampler);
}

static double activePercentage(ATGPUSampler *sampler, CFDictionaryRef channel) {
    double active = 0, total = 0;
    int32_t count = sampler->stateCount(channel);
    for (int32_t index = 0; index < count; index++) {
        CFStringRef name = sampler->stateName(channel, index);
        int64_t duration = sampler->stateResidency(channel, index);
        if (!name || duration < 0) return -1;
        if (!CFEqual(name, CFSTR("OFF")) && !CFEqual(name, CFSTR("IDLE")) &&
            !CFEqual(name, CFSTR("DOWN")) && !CFEqual(name, CFSTR("SLEEP"))) {
            active += duration;
        }
        total += duration;
    }
    return total > 0 ? 100 * active / total : -1;
}

double ATGPUSample(ATGPUSampler *sampler) {
    CFDictionaryRef current = sampler->createSample(sampler->subscription, sampler->channels, NULL);
    CFDictionaryRef previous = sampler->previous;
    sampler->previous = current;
    CFDictionaryRef delta = current && previous ? sampler->createDelta(previous, current, NULL) : NULL;
    if (previous) CFRelease(previous);
    if (!delta) return -1;

    double peak = -1;
    CFArrayRef channels = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (channels && CFGetTypeID(channels) == CFArrayGetTypeID()) {
        for (CFIndex index = 0; index < CFArrayGetCount(channels); index++) {
            CFDictionaryRef channel = CFArrayGetValueAtIndex(channels, index);
            if (CFGetTypeID(channel) != CFDictionaryGetTypeID()) continue;
            CFStringRef name = sampler->channelName(channel);
            if (!name || !CFEqual(name, CFSTR("GPUPH"))) continue;
            double value = activePercentage(sampler, channel);
            if (value > peak) peak = value;
        }
    }
    CFRelease(delta);
    return peak;
}
