// SVF equations, glides, channel trims and limiter adapted from BitChord. GPL-3.0.
#include "BitChordDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define SLOTS 10
#define CHANNELS 32
#define PARAMETERS 24
_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_LLONG_LOCK_FREE == 2, "Audio atomics must be lock-free");

struct BCDSP {
    atomic_uint references, version, parameters[PARAMETERS];
    atomic_ullong frames;
    atomic_uint inputRMS, outputRMS, peak, appliedLoudness, appliedTrim, appliedLimiter;
    atomic_int supported;
    BCDSPParameters target;
    float gain[SLOTS], q[SLOTS], preamp, balance;
    float a1[SLOTS], a2[SLOTS], a3[SLOTS], input[SLOTS], band[SLOTS], low[SLOTS];
    float state[CHANNELS][SLOTS][2], trims[CHANNELS];
    bool running[SLOTS];
    uint32_t active[SLOTS], channels, bytes;
    double sampleRate;
    enum { FLOAT32, FLOAT64, INT16, INT32 } encoding;
    float loudnessGain, blendTrim, glide, limiter, release;
};
static const float frequencies[SLOTS] = {60, 150, 400, 1000, 2500, 6000, 14000, 250, 1000, 4000};
static float bounded(float value, float low, float high, float fallback) { return isfinite(value) ? fminf(high, fmaxf(low, value)) : fallback; }
static unsigned bits(float value) { unsigned result; memcpy(&result, &value, sizeof(result)); return result; }
static float number(unsigned value) { float result; memcpy(&result, &value, sizeof(result)); return result; }

BCDSP *BCDSPCreate(void) {
    BCDSP *dsp = calloc(1, sizeof(*dsp));
    if (!dsp) return NULL;
    atomic_init(&dsp->references, 1); atomic_init(&dsp->version, 0);
    atomic_init(&dsp->frames, 0); atomic_init(&dsp->supported, 0);
    atomic_init(&dsp->inputRMS, 0); atomic_init(&dsp->outputRMS, 0); atomic_init(&dsp->peak, 0);
    atomic_init(&dsp->appliedLoudness, bits(1)); atomic_init(&dsp->appliedTrim, bits(1)); atomic_init(&dsp->appliedLimiter, bits(1));
    for (unsigned i = 0; i < PARAMETERS; ++i) atomic_init(&dsp->parameters[i], bits(i >= 22 ? 1 : i >= SLOTS && i < SLOTS * 2 ? 0.707f : 0));
    return dsp;
}
void BCDSPRelease(BCDSP *dsp) { if (atomic_fetch_sub_explicit(&dsp->references, 1, memory_order_acq_rel) == 1) free(dsp); }

void BCDSPSetParameters(BCDSP *dsp, const BCDSPParameters *parameters) {
    atomic_fetch_add_explicit(&dsp->version, 1, memory_order_seq_cst);
    for (unsigned i = 0; i < SLOTS; ++i) {
        atomic_store_explicit(&dsp->parameters[i], bits(bounded(parameters->gains[i], -12, 12, 0)), memory_order_seq_cst);
        atomic_store_explicit(&dsp->parameters[SLOTS + i], bits(bounded(parameters->qs[i], 0.05f, 10, 0.707f)), memory_order_seq_cst);
    }
    atomic_store_explicit(&dsp->parameters[20], bits(bounded(parameters->preamp, -30, 0, 0)), memory_order_seq_cst);
    atomic_store_explicit(&dsp->parameters[21], bits(bounded(parameters->balance, -1, 1, 0)), memory_order_seq_cst);
    atomic_store_explicit(&dsp->parameters[22], bits(bounded(parameters->loudnessGain, 0.17782794f, 1.41253754f, 1)), memory_order_seq_cst);
    atomic_store_explicit(&dsp->parameters[23], bits(bounded(parameters->blendTrim, 0.5f, 1, 1)), memory_order_seq_cst);
    atomic_fetch_add_explicit(&dsp->version, 1, memory_order_seq_cst);
}
static void readTarget(BCDSP *dsp) {
    unsigned version = atomic_load_explicit(&dsp->version, memory_order_seq_cst);
    if (version & 1) return;
    BCDSPParameters candidate;
    for (unsigned i = 0; i < SLOTS; ++i) {
        candidate.gains[i] = number(atomic_load_explicit(&dsp->parameters[i], memory_order_seq_cst));
        candidate.qs[i] = number(atomic_load_explicit(&dsp->parameters[SLOTS + i], memory_order_seq_cst));
    }
    candidate.preamp = number(atomic_load_explicit(&dsp->parameters[20], memory_order_seq_cst));
    candidate.balance = number(atomic_load_explicit(&dsp->parameters[21], memory_order_seq_cst));
    candidate.loudnessGain = number(atomic_load_explicit(&dsp->parameters[22], memory_order_seq_cst));
    candidate.blendTrim = number(atomic_load_explicit(&dsp->parameters[23], memory_order_seq_cst));
    if (version == atomic_load_explicit(&dsp->version, memory_order_seq_cst)) dsp->target = candidate;
}
void BCDSPReset(BCDSP *dsp) {
    readTarget(dsp);
    memcpy(dsp->gain, dsp->target.gains, sizeof(dsp->gain));
    memcpy(dsp->q, dsp->target.qs, sizeof(dsp->q));
    dsp->preamp = dsp->target.preamp; dsp->balance = dsp->target.balance;
    dsp->loudnessGain = dsp->target.loudnessGain; dsp->blendTrim = dsp->target.blendTrim;
    memset(dsp->state, 0, sizeof(dsp->state)); memset(dsp->running, 0, sizeof(dsp->running));
    dsp->limiter = 1;
}
bool BCDSPConfigure(BCDSP *dsp, const AudioStreamBasicDescription *format) {
    bool valid = format->mFormatID == kAudioFormatLinearPCM && format->mSampleRate >= 8000 && format->mSampleRate <= 768000 &&
        format->mChannelsPerFrame > 0 && format->mChannelsPerFrame <= CHANNELS && !(format->mFormatFlags & kAudioFormatFlagIsBigEndian);
    if (format->mFormatFlags & kAudioFormatFlagIsFloat) {
        valid = valid && (format->mBitsPerChannel == 32 || format->mBitsPerChannel == 64);
        dsp->encoding = format->mBitsPerChannel == 64 ? FLOAT64 : FLOAT32;
    } else {
        valid = valid && (format->mFormatFlags & kAudioFormatFlagIsSignedInteger) && (format->mBitsPerChannel == 16 || format->mBitsPerChannel == 32);
        dsp->encoding = format->mBitsPerChannel == 16 ? INT16 : INT32;
    }
    dsp->bytes = format->mBitsPerChannel / 8;
    unsigned frameBytes = dsp->bytes * ((format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? 1 : format->mChannelsPerFrame);
    valid = valid && frameBytes == format->mBytesPerFrame;
    dsp->channels = valid ? format->mChannelsPerFrame : 0; dsp->sampleRate = format->mSampleRate;
    dsp->glide = valid ? (float)-expm1(-1 / (0.04 * format->mSampleRate)) : 1;
    dsp->release = valid ? (float)-expm1(-1 / (0.08 * format->mSampleRate)) : 1;
    BCDSPReset(dsp); atomic_store(&dsp->supported, valid ? 1 : -1);
    return valid;
}
static bool bypass(const BCDSP *dsp) {
    if (fabsf(dsp->target.balance) >= 0.0005f || fabsf(dsp->balance - dsp->target.balance) >= 0.0005f ||
        fabsf(dsp->target.preamp) >= 0.01f || fabsf(dsp->preamp - dsp->target.preamp) >= 0.01f) return false;
    for (unsigned i = 0; i < SLOTS; ++i) if (fabsf(dsp->target.gains[i]) >= 0.01f || fabsf(dsp->gain[i] - dsp->target.gains[i]) >= 0.01f) return false;
    return true;
}
static unsigned prepare(BCDSP *dsp) {
    unsigned count = 0;
    for (unsigned i = 0; i < SLOTS; ++i) {
        dsp->gain[i] += (dsp->target.gains[i] - dsp->gain[i]) * 0.08f;
        dsp->q[i] = expf(logf(fmaxf(0.05f, dsp->q[i])) * 0.92f + logf(fmaxf(0.05f, dsp->target.qs[i])) * 0.08f);
        if (fabsf(dsp->gain[i]) < 0.01f) {
            if (dsp->running[i]) for (unsigned c = 0; c < dsp->channels; ++c) dsp->state[c][i][0] = dsp->state[c][i][1] = 0;
            dsp->running[i] = false; continue;
        }
        dsp->active[count++] = i; dsp->running[i] = true;
        float a = powf(10, dsp->gain[i] / 40), q = fmaxf(0.05f, dsp->q[i]);
        float g = tanf((float)M_PI * fminf(frequencies[i], (float)dsp->sampleRate * 0.45f) / (float)dsp->sampleRate), k;
        if (i == 0 || i == 7) {
            g /= sqrtf(a); k = 1 / q;
            dsp->input[i] = 1; dsp->band[i] = k * (a - 1); dsp->low[i] = a * a - 1;
        } else if (i == 6 || i == 9) {
            g *= sqrtf(a); k = 1 / q;
            dsp->input[i] = a * a; dsp->band[i] = k * (1 - a) * a; dsp->low[i] = 1 - a * a;
        } else {
            k = 1 / (q * a); dsp->input[i] = 1; dsp->band[i] = k * (a * a - 1); dsp->low[i] = 0;
        }
        dsp->a1[i] = 1 / (1 + g * (g + k)); dsp->a2[i] = g * dsp->a1[i]; dsp->a3[i] = g * dsp->a2[i];
    }
    dsp->preamp += (dsp->target.preamp - dsp->preamp) * 0.08f;
    dsp->balance += (dsp->target.balance - dsp->balance) * 0.08f;
    float preamp = powf(10, dsp->preamp / 20);
    for (unsigned c = 0; c < dsp->channels; ++c) dsp->trims[c] = preamp;
    if (dsp->channels == 2) { dsp->trims[0] *= fminf(1, 1 - dsp->balance); dsp->trims[1] *= fminf(1, 1 + dsp->balance); }
    return count;
}
static float readSample(const BCDSP *dsp, const void *pointer) {
    switch (dsp->encoding) {
        case FLOAT32: return *(const float *)pointer;
        case FLOAT64: return (float)*(const double *)pointer;
        case INT16: return *(const int16_t *)pointer / 32768.0f;
        case INT32: return (float)(*(const int32_t *)pointer / 2147483648.0);
    }
}
static void writeSample(const BCDSP *dsp, void *pointer, float value) {
    switch (dsp->encoding) {
        case FLOAT32: *(float *)pointer = value; break;
        case FLOAT64: *(double *)pointer = value; break;
        case INT16: *(int16_t *)pointer = (int16_t)fmaxf(-32768, fminf(32767, roundf(value * 32768))); break;
        case INT32: *(int32_t *)pointer = (int32_t)fmax(-2147483648.0, fmin(2147483647.0, round((double)value * 2147483648.0))); break;
    }
}
void BCDSPProcess(BCDSP *dsp, AudioBufferList *buffers, uint32_t frames) {
    if (!dsp->channels || !frames) return;
    uint8_t *planes[CHANNELS]; unsigned strides[CHANNELS], channels = 0;
    for (unsigned b = 0; b < buffers->mNumberBuffers; ++b) {
        AudioBuffer buffer = buffers->mBuffers[b]; unsigned stride = dsp->bytes * buffer.mNumberChannels;
        if (!buffer.mData || !stride || frames > buffer.mDataByteSize / stride || channels + buffer.mNumberChannels > dsp->channels) return;
        for (unsigned c = 0; c < buffer.mNumberChannels; ++c) { planes[channels] = (uint8_t *)buffer.mData + c * dsp->bytes; strides[channels++] = stride; }
    }
    if (channels != dsp->channels) return;
    readTarget(dsp); bool flat = bypass(dsp);
    // The final stage follows BitChord's LoudnessProcessor: normalization is
    // per deck, after EQ, with gain/overlap glides and one linked limiter.
    bool parked = flat && dsp->target.loudnessGain == 1 && dsp->target.blendTrim >= 1 &&
        fabsf(dsp->loudnessGain - 1) < 1e-4f && dsp->blendTrim >= 1 - 1e-4f && dsp->limiter >= 0.97f;
    if (parked) dsp->loudnessGain = dsp->blendTrim = dsp->limiter = 1;
    double inputEnergy = 0, outputEnergy = 0; float maximum = 0;
    unsigned active = 0;
    for (unsigned f = 0; f < frames; ++f) {
        if (!flat && f % 64 == 0) active = prepare(dsp);
        if (!parked) {
            dsp->loudnessGain += (dsp->target.loudnessGain - dsp->loudnessGain) * dsp->glide;
            dsp->blendTrim += (dsp->target.blendTrim - dsp->blendTrim) * dsp->glide;
        }
        float frame[CHANNELS], peak = 0;
        for (unsigned c = 0; c < channels; ++c) {
            float sample = readSample(dsp, planes[c] + (size_t)f * strides[c]);
            if (!isfinite(sample)) sample = 0;
            inputEnergy += (double)sample * sample;
            if (!flat) {
                for (unsigned n = 0; n < active; ++n) {
                    unsigned s = dsp->active[n]; float i1 = dsp->state[c][s][0], i2 = dsp->state[c][s][1];
                    float v3 = sample - i2, v1 = dsp->a1[s] * i1 + dsp->a2[s] * v3, v2 = i2 + dsp->a2[s] * i1 + dsp->a3[s] * v3;
                    dsp->state[c][s][0] = 2 * v1 - i1; dsp->state[c][s][1] = 2 * v2 - i2;
                    sample = dsp->input[s] * sample + dsp->band[s] * v1 + dsp->low[s] * v2;
                }
                sample *= dsp->trims[c];
            }
            if (!parked) sample *= dsp->loudnessGain * dsp->blendTrim;
            frame[c] = sample; peak = fmaxf(peak, fabsf(sample));
        }
        if (!parked) { float wanted = peak > 0.985f ? 0.985f / peak : 1; dsp->limiter = wanted < dsp->limiter ? wanted : dsp->limiter + (wanted - dsp->limiter) * dsp->release; }
        for (unsigned c = 0; c < channels; ++c) {
            float sample = frame[c] * dsp->limiter;
            if (!parked) writeSample(dsp, planes[c] + (size_t)f * strides[c], sample);
            outputEnergy += (double)sample * sample; maximum = fmaxf(maximum, fabsf(sample));
        }
        if (f % 64 == 63) for (unsigned c = 0; c < channels; ++c) for (unsigned s = 0; s < SLOTS; ++s) for (unsigned j = 0; j < 2; ++j)
            if (fabsf(dsp->state[c][s][j]) < 1e-12f) dsp->state[c][s][j] = 0;
    }
    atomic_store_explicit(&dsp->inputRMS, bits((float)sqrt(inputEnergy / frames / channels)), memory_order_relaxed);
    atomic_store_explicit(&dsp->outputRMS, bits((float)sqrt(outputEnergy / frames / channels)), memory_order_relaxed);
    atomic_store_explicit(&dsp->peak, bits(maximum), memory_order_relaxed);
    atomic_store_explicit(&dsp->appliedLoudness, bits(dsp->loudnessGain), memory_order_relaxed);
    atomic_store_explicit(&dsp->appliedTrim, bits(dsp->blendTrim), memory_order_relaxed);
    atomic_store_explicit(&dsp->appliedLimiter, bits(dsp->limiter), memory_order_relaxed);
    atomic_fetch_add_explicit(&dsp->frames, frames, memory_order_relaxed);
}
BCDSPStatistics BCDSPGetStatistics(const BCDSP *dsp) {
    return (BCDSPStatistics){atomic_load(&dsp->frames), number(atomic_load(&dsp->inputRMS)), number(atomic_load(&dsp->outputRMS)), number(atomic_load(&dsp->peak)), atomic_load(&dsp->supported), number(atomic_load(&dsp->appliedLoudness)), number(atomic_load(&dsp->appliedTrim)), number(atomic_load(&dsp->appliedLimiter))};
}
static void tapInit(MTAudioProcessingTapRef tap, void *client, void **storage) {
    BCDSP *dsp = client; atomic_fetch_add_explicit(&dsp->references, 1, memory_order_relaxed); *storage = dsp;
}
static void tapFinalize(MTAudioProcessingTapRef tap) { BCDSPRelease(MTAudioProcessingTapGetStorage(tap)); }
static void tapPrepare(MTAudioProcessingTapRef tap, CMItemCount maximumFrames, const AudioStreamBasicDescription *format) { BCDSPConfigure(MTAudioProcessingTapGetStorage(tap), format); }
static void tapUnprepare(MTAudioProcessingTapRef tap) { }
static void tapProcess(MTAudioProcessingTapRef tap, CMItemCount requested, MTAudioProcessingTapFlags flags, AudioBufferList *buffers, CMItemCount *provided, MTAudioProcessingTapFlags *flagsOut) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, requested, buffers, flagsOut, NULL, provided);
    if (status != noErr) { *provided = 0; return; }
    BCDSP *dsp = MTAudioProcessingTapGetStorage(tap);
    if (*flagsOut & kMTAudioProcessingTapFlag_StartOfStream) BCDSPReset(dsp);
    if (*provided > 0) BCDSPProcess(dsp, buffers, (uint32_t)*provided);
}
MTAudioProcessingTapRef BCDSPCreateTap(BCDSP *dsp, bool wholeMix, OSStatus *status) {
    MTAudioProcessingTapCallbacks callbacks = {kMTAudioProcessingTapCallbacksVersion_0, dsp, tapInit, tapFinalize, tapPrepare, tapUnprepare, tapProcess};
    MTAudioProcessingTapRef tap = NULL;
    if (wholeMix) {
        if (__builtin_available(macOS 27.0, iOS 27.0, tvOS 27.0, *)) *status = MTAudioProcessingTapCreateWithPreferredFormat(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, NULL, &tap);
        else *status = kAudio_ParamError;
    } else *status = MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap);
    return tap;
}
