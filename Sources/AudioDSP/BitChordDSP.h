// Native adaptation of BitChord EqualizerProcessor and PeakLimiter. GPL-3.0.
#pragma once
#include <AudioToolbox/AudioToolbox.h>
#include <MediaToolbox/MediaToolbox.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct BCDSP BCDSP;
typedef struct {
    float gains[10];
    float qs[10];
    float preamp;
    float balance;
    float loudnessGain;
    float blendTrim;
} BCDSPParameters;
typedef struct {
    uint64_t frames;
    float inputRMS;
    float outputRMS;
    float peak;
    int formatSupported; // 0 until prepared, 1 for supported PCM, -1 otherwise.
    float loudnessGain;
    float blendTrim;
    float limiterGain;
} BCDSPStatistics;

BCDSP * _Nullable BCDSPCreate(void);
void BCDSPRelease(BCDSP * _Nonnull dsp);
// One settings writer; the audio thread never waits for it.
void BCDSPSetParameters(BCDSP * _Nonnull dsp, const BCDSPParameters * _Nonnull parameters);
bool BCDSPConfigure(BCDSP * _Nonnull dsp, const AudioStreamBasicDescription * _Nonnull format);
void BCDSPReset(BCDSP * _Nonnull dsp);
void BCDSPProcess(BCDSP * _Nonnull dsp, AudioBufferList * _Nonnull buffers, uint32_t frames);
BCDSPStatistics BCDSPGetStatistics(const BCDSP * _Nonnull dsp);
MTAudioProcessingTapRef _Nullable BCDSPCreateTap(BCDSP * _Nonnull dsp, bool wholeMix, OSStatus * _Nonnull status) CF_RETURNS_RETAINED;
