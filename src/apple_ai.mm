#import "apple_ai.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define CVP_AU_MAX_CH 8
#define CVP_AU_MAX_FRAMES 4096

struct cvp_apple_ai {
    AudioComponentInstance au;
    bool initialized;
    bool failed;
    uint32_t sample_rate;
    uint32_t channels;
    float last_mix_pct;
    int last_mode;

    /* Scratch buffers for lock-free/zero-alloc render callback */
    float in_scratch[CVP_AU_MAX_CH][CVP_AU_MAX_FRAMES];
    float out_scratch[CVP_AU_MAX_CH][CVP_AU_MAX_FRAMES];
    uint32_t current_frames;
    uint32_t current_channels;
    uint64_t sample_cursor;
};

static OSStatus au_render_input_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData)
{
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;
    cvp_apple_ai_t *ai = (cvp_apple_ai_t *)inRefCon;
    if (!ai || !ioData)
        return noErr;

    uint32_t copy_frames = inNumberFrames;
    if (copy_frames > ai->current_frames)
        copy_frames = ai->current_frames;
    if (copy_frames > CVP_AU_MAX_FRAMES)
        copy_frames = CVP_AU_MAX_FRAMES;

    UInt32 n_bufs = ioData->mNumberBuffers;
    for (UInt32 b = 0; b < n_bufs; b++) {
        float *dst = (float *)ioData->mBuffers[b].mData;
        if (!dst)
            continue;
        if (b < ai->current_channels && b < CVP_AU_MAX_CH) {
            memcpy(dst, ai->in_scratch[b], copy_frames * sizeof(float));
            if (inNumberFrames > copy_frames) {
                memset(dst + copy_frames, 0, (inNumberFrames - copy_frames) * sizeof(float));
            }
        } else {
            memset(dst, 0, inNumberFrames * sizeof(float));
        }
    }
    return noErr;
}

static bool init_au(cvp_apple_ai_t *ai, uint32_t sample_rate, uint32_t channels)
{
    if (ai->au) {
        if (ai->initialized) {
            AudioUnitUninitialize(ai->au);
            ai->initialized = false;
        }
        AudioComponentInstanceDispose(ai->au);
        ai->au = NULL;
    }

    ai->sample_rate = sample_rate > 0 ? sample_rate : 48000;
    ai->channels = (channels >= 2) ? 2 : 1; /* AUSoundIsolation supports 1-1 and 2-2 cleanly */
    ai->failed = false;

    AudioComponentDescription desc = {};
    desc.componentType = kAudioUnitType_Effect;
    desc.componentSubType = kAudioUnitSubType_AUSoundIsolation;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) {
        ai->failed = true;
        return false;
    }
    if (AudioComponentInstanceNew(comp, &ai->au) != noErr || !ai->au) {
        ai->failed = true;
        return false;
    }

    AudioStreamBasicDescription asbd = {};
    asbd.mSampleRate = (Float64)ai->sample_rate;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved;
    asbd.mBytesPerPacket = sizeof(Float32);
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerFrame = sizeof(Float32);
    asbd.mChannelsPerFrame = ai->channels;
    asbd.mBitsPerChannel = 32;

    OSStatus err = noErr;
    err |= AudioUnitSetProperty(ai->au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, sizeof(asbd));
    err |= AudioUnitSetProperty(ai->au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &asbd, sizeof(asbd));

    UInt32 maxFrames = CVP_AU_MAX_FRAMES;
    err |= AudioUnitSetProperty(ai->au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof(maxFrames));

    AURenderCallbackStruct cb = {};
    cb.inputProc = au_render_input_cb;
    cb.inputProcRefCon = ai;
    err |= AudioUnitSetProperty(ai->au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));

    if (err != noErr || AudioUnitInitialize(ai->au) != noErr) {
        AudioComponentInstanceDispose(ai->au);
        ai->au = NULL;
        ai->failed = true;
        return false;
    }

    ai->initialized = true;
    ai->last_mix_pct = -1.0f;
    ai->last_mode = -1;
    return true;
}

cvp_apple_ai_t *cvp_apple_ai_create(uint32_t sample_rate, uint32_t channels)
{
    cvp_apple_ai_t *ai = (cvp_apple_ai_t *)calloc(1, sizeof(cvp_apple_ai_t));
    if (!ai)
        return NULL;
    init_au(ai, sample_rate, channels);
    return ai;
}

void cvp_apple_ai_destroy(cvp_apple_ai_t *ai)
{
    if (!ai)
        return;
    if (ai->au) {
        if (ai->initialized) {
            AudioUnitUninitialize(ai->au);
        }
        AudioComponentInstanceDispose(ai->au);
        ai->au = NULL;
    }
    free(ai);
}

void cvp_apple_ai_configure(cvp_apple_ai_t *ai, uint32_t sample_rate, uint32_t channels)
{
    if (!ai)
        return;
    uint32_t sr = sample_rate > 0 ? sample_rate : 48000;
    uint32_t ch = (channels >= 2) ? 2 : 1;
    if (ai->sample_rate == sr && ai->channels == ch && ai->initialized)
        return;
    init_au(ai, sr, ch);
}

void cvp_apple_ai_reset(cvp_apple_ai_t *ai)
{
    if (!ai || !ai->au || !ai->initialized)
        return;
    AudioUnitReset(ai->au, kAudioUnitScope_Global, 0);
    ai->sample_cursor = 0;
}

bool cvp_apple_ai_is_available(const cvp_apple_ai_t *ai)
{
    return ai && ai->initialized && !ai->failed && ai->au != NULL;
}

bool cvp_apple_ai_process(cvp_apple_ai_t *ai, float *const *samples, uint32_t num_frames, float mix_01, bool hq_voice)
{
    if (!cvp_apple_ai_is_available(ai) || !samples || num_frames == 0)
        return false;

    float mix_pct = mix_01 * 100.0f;
    if (mix_pct < 0.0f) mix_pct = 0.0f;
    if (mix_pct > 100.0f) mix_pct = 100.0f;
    if (fabsf(ai->last_mix_pct - mix_pct) > 0.5f) {
        AudioUnitSetParameter(ai->au, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, mix_pct, 0);
        ai->last_mix_pct = mix_pct;
    }

    int target_mode = 1;
    if (hq_voice) {
        if (@available(macOS 15.0, *)) {
            target_mode = (int)kAUSoundIsolationSoundType_HighQualityVoice;
        } else {
            target_mode = (int)kAUSoundIsolationSoundType_Voice;
        }
    }
    if (ai->last_mode != target_mode) {
        OSStatus m_err = AudioUnitSetParameter(ai->au, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, (AudioUnitParameterValue)target_mode, 0);
        if (m_err != noErr && target_mode != (int)kAUSoundIsolationSoundType_Voice) {
            AudioUnitSetParameter(ai->au, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, (AudioUnitParameterValue)kAUSoundIsolationSoundType_Voice, 0);
        }
        ai->last_mode = target_mode;
    }

    uint32_t ch = ai->channels;
    uint32_t offset = 0;
    while (offset < num_frames) {
        uint32_t chunk = num_frames - offset;
        if (chunk > CVP_AU_MAX_FRAMES)
            chunk = CVP_AU_MAX_FRAMES;

        ai->current_frames = chunk;
        ai->current_channels = ch;
        for (uint32_t c = 0; c < ch; c++) {
            if (samples[c]) {
                memcpy(ai->in_scratch[c], samples[c] + offset, chunk * sizeof(float));
            } else {
                memset(ai->in_scratch[c], 0, chunk * sizeof(float));
            }
        }

        /* Stack-allocate AudioBufferList for up to 2 channels */
        uint8_t abl_mem[sizeof(AudioBufferList) + sizeof(AudioBuffer) * (CVP_AU_MAX_CH - 1)];
        AudioBufferList *abl = (AudioBufferList *)abl_mem;
        abl->mNumberBuffers = ch;
        for (uint32_t c = 0; c < ch; c++) {
            abl->mBuffers[c].mNumberChannels = 1;
            abl->mBuffers[c].mDataByteSize = chunk * (UInt32)sizeof(float);
            abl->mBuffers[c].mData = ai->out_scratch[c];
        }

        AudioUnitRenderActionFlags flags = 0;
        AudioTimeStamp ts = {};
        ts.mFlags = kAudioTimeStampSampleTimeValid;
        ts.mSampleTime = (Float64)ai->sample_cursor;

        OSStatus st = AudioUnitRender(ai->au, &flags, &ts, 0, chunk, abl);
        if (st != noErr) {
            return false;
        }
        ai->sample_cursor += chunk;

        for (uint32_t c = 0; c < ch; c++) {
            if (samples[c]) {
                memcpy(samples[c] + offset, ai->out_scratch[c], chunk * sizeof(float));
            }
        }
        offset += chunk;
    }
    return true;
}
