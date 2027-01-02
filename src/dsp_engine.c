#include "dsp_engine.h"
#include "apple_ai.h"
#include "rnnoise.h"

#include <Accelerate/Accelerate.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static inline float clampf(float x, float lo, float hi)
{
    if (isnan(x)) x = 0.0f;
    return x < lo ? lo : (x > hi ? hi : x);
}

static inline float db_to_lin(float db)
{
    return powf(10.0f, db * 0.05f);
}

static inline float lin_to_db(float lin)
{
    return 20.0f * log10f(lin > 1e-6f ? lin : 1e-6f);
}

static uint64_t monotonic_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static _Atomic uint64_t g_bus_last_active_ns = 0;

bool cvp_shared_voice_is_speaking(void)
{
    uint64_t last = atomic_load_explicit(&g_bus_last_active_ns, memory_order_relaxed);
    uint64_t now = monotonic_ns();
    return last != 0 && (now >= last) && ((now - last) < 400000000ULL);
}

typedef struct biquad {
    float b0, b1, b2, a1, a2;
    float z1, z2;
} biquad_t;

static inline float biquad_tick(biquad_t *q, float x)
{
    float y = q->b0 * x + q->z1;
    q->z1 = q->b1 * x - q->a1 * y + q->z2;
    q->z2 = q->b2 * x - q->a2 * y;
    return y;
}

static void biquad_identity(biquad_t *q)
{
    q->b0 = 1.0f;
    q->b1 = 0.0f;
    q->b2 = 0.0f;
    q->a1 = 0.0f;
    q->a2 = 0.0f;
}

static void biquad_hpf(biquad_t *q, float sr, float fc, float q_val)
{
    if (fc <= 1.0f || sr <= 0.0f) {
        biquad_identity(q);
        return;
    }
    float w0 = 2.0f * (float)M_PI * clampf(fc, 15.0f, sr * 0.4f) / sr;
    float cosw = cosf(w0);
    float alpha = sinf(w0) / (2.0f * q_val);
    float a0 = 1.0f + alpha;
    q->b0 = ((1.0f + cosw) * 0.5f) / a0;
    q->b1 = (-(1.0f + cosw)) / a0;
    q->b2 = ((1.0f + cosw) * 0.5f) / a0;
    q->a1 = (-2.0f * cosw) / a0;
    q->a2 = (1.0f - alpha) / a0;
}

static void biquad_low_shelf(biquad_t *q, float sr, float fc, float db_gain, float slope)
{
    if (fabsf(db_gain) < 0.05f || sr <= 0.0f) {
        biquad_identity(q);
        return;
    }
    float A = powf(10.0f, db_gain / 40.0f);
    float w0 = 2.0f * (float)M_PI * clampf(fc, 20.0f, sr * 0.4f) / sr;
    float cosw = cosf(w0);
    float sinw = sinf(w0);
    float alpha = (sinw * 0.5f) * sqrtf((A + 1.0f / A) * (1.0f / slope - 1.0f) + 2.0f);
    float sqA2a = 2.0f * sqrtf(A) * alpha;

    float a0 = (A + 1.0f) + (A - 1.0f) * cosw + sqA2a;
    q->b0 = (A * ((A + 1.0f) - (A - 1.0f) * cosw + sqA2a)) / a0;
    q->b1 = (2.0f * A * ((A - 1.0f) - (A + 1.0f) * cosw)) / a0;
    q->b2 = (A * ((A + 1.0f) - (A - 1.0f) * cosw - sqA2a)) / a0;
    q->a1 = (-2.0f * ((A - 1.0f) + (A + 1.0f) * cosw)) / a0;
    q->a2 = ((A + 1.0f) + (A - 1.0f) * cosw - sqA2a) / a0;
}

static void biquad_high_shelf(biquad_t *q, float sr, float fc, float db_gain, float slope)
{
    if (fabsf(db_gain) < 0.05f || sr <= 0.0f) {
        biquad_identity(q);
        return;
    }
    float A = powf(10.0f, db_gain / 40.0f);
    float w0 = 2.0f * (float)M_PI * clampf(fc, 200.0f, sr * 0.42f) / sr;
    float cosw = cosf(w0);
    float sinw = sinf(w0);
    float alpha = (sinw * 0.5f) * sqrtf((A + 1.0f / A) * (1.0f / slope - 1.0f) + 2.0f);
    float sqA2a = 2.0f * sqrtf(A) * alpha;

    float a0 = (A + 1.0f) - (A - 1.0f) * cosw + sqA2a;
    q->b0 = (A * ((A + 1.0f) + (A - 1.0f) * cosw + sqA2a)) / a0;
    q->b1 = (-2.0f * A * ((A - 1.0f) + (A + 1.0f) * cosw)) / a0;
    q->b2 = (A * ((A + 1.0f) + (A - 1.0f) * cosw - sqA2a)) / a0;
    q->a1 = (2.0f * ((A - 1.0f) - (A + 1.0f) * cosw)) / a0;
    q->a2 = ((A + 1.0f) - (A - 1.0f) * cosw - sqA2a) / a0;
}

static void biquad_peaking(biquad_t *q, float sr, float fc, float q_val, float db_gain)
{
    if (fabsf(db_gain) < 0.05f || sr <= 0.0f) {
        biquad_identity(q);
        return;
    }
    float A = powf(10.0f, db_gain / 40.0f);
    float w0 = 2.0f * (float)M_PI * clampf(fc, 40.0f, sr * 0.4f) / sr;
    float cosw = cosf(w0);
    float alpha = sinf(w0) / (2.0f * q_val);

    float a0 = 1.0f + alpha / A;
    q->b0 = (1.0f + alpha * A) / a0;
    q->b1 = (-2.0f * cosw) / a0;
    q->b2 = (1.0f - alpha * A) / a0;
    q->a1 = (-2.0f * cosw) / a0;
    q->a2 = (1.0f - alpha / A) / a0;
}

typedef struct rnnoise_chan_state {
    DenoiseState *st;
    float in_ring[CVP_RNNOISE_FRAME];
    float dry_ring[CVP_RNNOISE_FRAME];
    float out_ring[CVP_RNNOISE_FRAME];
    int ring_pos;
    float last_vad;
} rnnoise_chan_state_t;

typedef struct limiter_state {
    float delay_buf[CVP_MAX_CHANNELS][CVP_LOOKAHEAD_MAX];
    float prev_sample[CVP_MAX_CHANNELS];
    int write_pos;
    int lookahead_samples;
    float env_gain;
} limiter_state_t;

struct cvp_dsp {
    uint32_t sample_rate;
    uint32_t channels;

    cvp_params_t params;
    bool voice_bus_muted;
    cvp_telemetry_t telemetry;

    biquad_t hpf[CVP_MAX_CHANNELS];
    biquad_t eq_warmth[CVP_MAX_CHANNELS];
    biquad_t eq_mud[CVP_MAX_CHANNELS];
    biquad_t eq_presence[CVP_MAX_CHANNELS];
    float cfg_hpf_hz;
    float cfg_warmth_db;
    float cfg_mud_db;
    float cfg_presence_db;

    rnnoise_chan_state_t rnn[CVP_MAX_CHANNELS];
    cvp_apple_ai_t *apple_ai;
    uint32_t resamp_pos;
    float resamp_last_in[CVP_MAX_CHANNELS];
    float resamp_prev_out[CVP_MAX_CHANNELS];
    float resamp_last_out[CVP_MAX_CHANNELS];

    float gate_env;
    float gate_gain;
    int gate_hold_samples;

    biquad_t deess_sc_hpf[CVP_MAX_CHANNELS];
    biquad_t deess_cut_shelf[CVP_MAX_CHANNELS];
    float deess_sib_env;
    float deess_bb_env;
    float deess_gr_db;

    biquad_t k_shelf[CVP_MAX_CHANNELS];
    biquad_t k_hpf[CVP_MAX_CHANNELS];
    float agc_rms_sq;
    float agc_gain_lin;

    limiter_state_t lim;

    float meter_in_peak;
    float meter_out_peak;
    float meter_lufs_sq;
    float meter_gr_db;
    float scope_in_accum;
    float scope_out_accum;
    uint32_t scope_sample_accum;
};

void cvp_params_default(cvp_params_t *p)
{
    if (!p)
        return;
    memset(p, 0, sizeof(*p));
    p->bypass = false;
    p->input_mode = CVP_INPUT_STEREO;
    p->input_gain_db = 0.0f;

    p->hpf_hz = 80.0f;
    p->eq_warmth_db = 1.5f;
    p->eq_mud_db = -2.0f;
    p->eq_presence_db = 2.0f;

    p->denoise_enabled = true;
    p->ai_engine = CVP_AI_APPLE_ANE;
    p->denoise_mix = 0.85f;
    p->gate_enabled = true;
    p->gate_threshold_db = -54.0f;

    p->deesser_enabled = true;
    p->deesser_amount = 0.45f;

    p->agc_enabled = true;
    p->agc_target_db = -16.0f;
    p->agc_max_boost_db = 14.0f;
    p->agc_max_cut_db = 12.0f;
    p->agc_gate_db = -48.0f;
    p->agc_speed = CVP_AGC_BROADCAST;

    p->limiter_enabled = true;
    p->limiter_ceiling_db = -1.0f;
    p->limiter_release_ms = 80.0f;
}

void cvp_params_preset(cvp_params_t *p, int preset_id)
{
    cvp_params_default(p);
    switch (preset_id) {
    case 0: /* YouTube 講解 (Audient iD14 推薦) */
        break;
    case 1: /* 深夜細聲錄片 (+20dB 拉聲 + 雙引擎強降噪) */
        p->ai_engine = CVP_AI_HYBRID;
        p->denoise_mix = 0.90f;
        p->gate_threshold_db = -58.0f;
        p->agc_target_db = -14.5f;
        p->agc_max_boost_db = 20.0f;
        p->agc_gate_db = -52.0f;
        p->deesser_amount = 0.50f;
        break;
    case 2: /* 激情直播防爆音 */
        p->hpf_hz = 100.0f;
        p->ai_engine = CVP_AI_RNNOISE;
        p->denoise_mix = 0.80f;
        p->gate_threshold_db = -50.0f;
        p->agc_target_db = -15.0f;
        p->agc_max_boost_db = 10.0f;
        p->agc_max_cut_db = 16.0f;
        p->agc_gate_db = -45.0f;
        p->agc_speed = CVP_AGC_FAST;
        p->limiter_ceiling_db = -1.5f;
        p->limiter_release_ms = 60.0f;
        break;
    case 3: /* 錄音室 Podcast 暖厚人聲 */
        p->hpf_hz = 70.0f;
        p->eq_warmth_db = 3.5f;
        p->eq_mud_db = -3.0f;
        p->eq_presence_db = 2.5f;
        p->ai_engine = CVP_AI_APPLE_ANE;
        p->denoise_mix = 0.78f;
        p->deesser_amount = 0.55f;
        p->agc_target_db = -16.0f;
        p->agc_speed = CVP_AGC_SLOW;
        break;
    case 4: /* 原生直出 (Bypass) */
        p->bypass = true;
        break;
    default:
        break;
    }
}

static void refresh_filter_coeffs(cvp_dsp_t *dsp)
{
    const float sr = (float)(dsp->sample_rate > 0 ? dsp->sample_rate : 48000);
    const cvp_params_t *p = &dsp->params;
    dsp->cfg_hpf_hz = p->hpf_hz;
    dsp->cfg_warmth_db = p->eq_warmth_db;
    dsp->cfg_mud_db = p->eq_mud_db;
    dsp->cfg_presence_db = p->eq_presence_db;

    for (uint32_t c = 0; c < CVP_MAX_CHANNELS; c++) {
        biquad_hpf(&dsp->hpf[c], sr, p->hpf_hz, 0.70710678f);
        biquad_low_shelf(&dsp->eq_warmth[c], sr, 180.0f, p->eq_warmth_db, 0.85f);
        biquad_peaking(&dsp->eq_mud[c], sr, 350.0f, 1.25f, p->eq_mud_db);
        biquad_high_shelf(&dsp->eq_presence[c], sr, 3500.0f, p->eq_presence_db, 0.85f);
        biquad_hpf(&dsp->deess_sc_hpf[c], sr, 5800.0f, 0.9f);
        biquad_high_shelf(&dsp->k_shelf[c], sr, 1681.97f, 4.0f, 1.0f);
        biquad_hpf(&dsp->k_hpf[c], sr, 38.135f, 0.500327f);
    }
}

/* The bundled RNNoise lazily allocates shared FFT tables on its first frame. */
static void warm_up_rnnoise(void)
{
    DenoiseState *st = rnnoise_create(NULL);
    if (!st) return;
    float silence[CVP_RNNOISE_FRAME] = {0}, out[CVP_RNNOISE_FRAME];
    rnnoise_process_frame(st, out, silence);
    rnnoise_destroy(st);
}

cvp_dsp_t *cvp_dsp_create(uint32_t sample_rate, uint32_t channels)
{
    cvp_dsp_t *dsp = (cvp_dsp_t *)calloc(1, sizeof(cvp_dsp_t));
    if (!dsp)
        return NULL;

    cvp_params_default(&dsp->params);
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, warm_up_rnnoise);
    for (uint32_t c = 0; c < CVP_MAX_CHANNELS; c++) {
        dsp->rnn[c].st = rnnoise_create(NULL);
    }
    dsp->apple_ai = cvp_apple_ai_create(sample_rate, channels);
    atomic_store_explicit(&dsp->telemetry.apple_ai_ready, cvp_apple_ai_is_available(dsp->apple_ai), memory_order_relaxed);
    cvp_dsp_configure(dsp, sample_rate, channels);
    cvp_dsp_reset(dsp);
    return dsp;
}

void cvp_dsp_destroy(cvp_dsp_t *dsp)
{
    if (!dsp)
        return;
    for (uint32_t c = 0; c < CVP_MAX_CHANNELS; c++) {
        if (dsp->rnn[c].st) {
            rnnoise_destroy(dsp->rnn[c].st);
            dsp->rnn[c].st = NULL;
        }
    }
    if (dsp->apple_ai) {
        cvp_apple_ai_destroy(dsp->apple_ai);
        dsp->apple_ai = NULL;
    }
    free(dsp);
}

static void reset_resampler(cvp_dsp_t *dsp)
{
    dsp->resamp_pos = 0;
    memset(dsp->resamp_last_in, 0, sizeof(dsp->resamp_last_in));
    memset(dsp->resamp_prev_out, 0, sizeof(dsp->resamp_prev_out));
    memset(dsp->resamp_last_out, 0, sizeof(dsp->resamp_last_out));
}

void cvp_dsp_reset(cvp_dsp_t *dsp)
{
    if (!dsp)
        return;
    for (uint32_t c = 0; c < CVP_MAX_CHANNELS; c++) {
        dsp->hpf[c].z1 = dsp->hpf[c].z2 = 0.0f;
        dsp->eq_warmth[c].z1 = dsp->eq_warmth[c].z2 = 0.0f;
        dsp->eq_mud[c].z1 = dsp->eq_mud[c].z2 = 0.0f;
        dsp->eq_presence[c].z1 = dsp->eq_presence[c].z2 = 0.0f;
        dsp->deess_sc_hpf[c].z1 = dsp->deess_sc_hpf[c].z2 = 0.0f;
        dsp->deess_cut_shelf[c].z1 = dsp->deess_cut_shelf[c].z2 = 0.0f;
        biquad_identity(&dsp->deess_cut_shelf[c]);
        dsp->k_shelf[c].z1 = dsp->k_shelf[c].z2 = 0.0f;
        dsp->k_hpf[c].z1 = dsp->k_hpf[c].z2 = 0.0f;

        memset(dsp->rnn[c].in_ring, 0, sizeof(dsp->rnn[c].in_ring));
        memset(dsp->rnn[c].dry_ring, 0, sizeof(dsp->rnn[c].dry_ring));
        memset(dsp->rnn[c].out_ring, 0, sizeof(dsp->rnn[c].out_ring));
        dsp->rnn[c].ring_pos = 0;
        dsp->rnn[c].last_vad = 0.0f;
        memset(dsp->lim.delay_buf[c], 0, sizeof(dsp->lim.delay_buf[c]));
        dsp->lim.prev_sample[c] = 0.0f;
    }
    if (dsp->apple_ai)
        cvp_apple_ai_reset(dsp->apple_ai);
    reset_resampler(dsp);
    dsp->gate_env = 0.0f;
    dsp->gate_gain = 1.0f;
    dsp->gate_hold_samples = 0;
    dsp->deess_sib_env = 0.0f;
    dsp->deess_bb_env = 0.0f;
    dsp->deess_gr_db = 0.0f;
    dsp->agc_rms_sq = 0.0f;
    dsp->agc_gain_lin = 1.0f;
    dsp->lim.write_pos = 0;
    dsp->lim.env_gain = 1.0f;
    dsp->meter_in_peak = -90.0f;
    dsp->meter_out_peak = -90.0f;
    dsp->meter_lufs_sq = 1e-9f;
    dsp->meter_gr_db = 0.0f;
    dsp->scope_in_accum = 0.0f;
    dsp->scope_out_accum = 0.0f;
    dsp->scope_sample_accum = 0;

    atomic_store_explicit(&dsp->telemetry.input_peak_db, -90.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.output_peak_db, -90.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.output_lufs_db, -70.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.denoise_vad, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.deesser_gr_db, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.agc_gain_db, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.limiter_gr_db, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.processed_frames, 0, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.scope_write_idx, 0, memory_order_relaxed);
    for (int i = 0; i < CVP_SCOPE_POINTS; i++) {
        atomic_store_explicit(&dsp->telemetry.scope_in_db[i], -70.0f, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.scope_out_db[i], -70.0f, memory_order_relaxed);
    }
}

void cvp_dsp_configure(cvp_dsp_t *dsp, uint32_t sample_rate, uint32_t channels)
{
    if (!dsp)
        return;
    if (dsp->sample_rate != sample_rate || dsp->channels != channels)
        reset_resampler(dsp);
    dsp->sample_rate = sample_rate > 0 ? sample_rate : 48000;
    dsp->channels = channels > 0 ? (channels > CVP_MAX_CHANNELS ? CVP_MAX_CHANNELS : channels) : 1;
    int la = (int)(0.003f * (float)dsp->sample_rate);
    if (la < 16) la = 16;
    if (la >= CVP_LOOKAHEAD_MAX) la = CVP_LOOKAHEAD_MAX - 1;
    dsp->lim.lookahead_samples = la;

    if (dsp->apple_ai) {
        cvp_apple_ai_configure(dsp->apple_ai, dsp->sample_rate, dsp->channels);
        atomic_store_explicit(&dsp->telemetry.apple_ai_ready, cvp_apple_ai_is_available(dsp->apple_ai), memory_order_relaxed);
    }
    refresh_filter_coeffs(dsp);
}

void cvp_dsp_set_params(cvp_dsp_t *dsp, const cvp_params_t *params)
{
    if (!dsp || !params)
        return;
    cvp_params_t clean = *params;
    clean.input_mode = (clean.input_mode < 0 || clean.input_mode > 3) ? 0 : clean.input_mode;
    clean.input_gain_db = clampf(clean.input_gain_db, -12.0f, 18.0f);
    clean.hpf_hz = clampf(clean.hpf_hz, 0.0f, 200.0f);
    clean.eq_warmth_db = clampf(clean.eq_warmth_db, -6.0f, 9.0f);
    clean.eq_mud_db = clampf(clean.eq_mud_db, -9.0f, 6.0f);
    clean.eq_presence_db = clampf(clean.eq_presence_db, -6.0f, 9.0f);
    clean.ai_engine = (clean.ai_engine < 0 || clean.ai_engine > 2) ? 0 : clean.ai_engine;
    clean.denoise_mix = clampf(clean.denoise_mix, 0.0f, 1.0f);
    clean.gate_threshold_db = clampf(clean.gate_threshold_db, -80.0f, -15.0f);
    clean.deesser_amount = clampf(clean.deesser_amount, 0.0f, 1.0f);
    clean.agc_target_db = clampf(clean.agc_target_db, -32.0f, -6.0f);
    clean.agc_max_boost_db = clampf(clean.agc_max_boost_db, 0.0f, 30.0f);
    clean.agc_max_cut_db = clampf(clean.agc_max_cut_db, 0.0f, 24.0f);
    clean.agc_gate_db = clampf(clean.agc_gate_db, -75.0f, -20.0f);
    clean.limiter_ceiling_db = clampf(clean.limiter_ceiling_db, -12.0f, -0.05f);
    clean.limiter_release_ms = clampf(clean.limiter_release_ms, 10.0f, 500.0f);

    dsp->params = clean;
    if (fabsf(dsp->cfg_hpf_hz - clean.hpf_hz) > 0.5f ||
        fabsf(dsp->cfg_warmth_db - clean.eq_warmth_db) > 0.05f ||
        fabsf(dsp->cfg_mud_db - clean.eq_mud_db) > 0.05f ||
        fabsf(dsp->cfg_presence_db - clean.eq_presence_db) > 0.05f) {
        refresh_filter_coeffs(dsp);
    }
}

void cvp_dsp_get_params(const cvp_dsp_t *dsp, cvp_params_t *out_params)
{
    if (!dsp || !out_params)
        return;
    *out_params = dsp->params;
}

const cvp_telemetry_t *cvp_dsp_telemetry(const cvp_dsp_t *dsp)
{
    return dsp ? &dsp->telemetry : NULL;
}

static float rnnoise_step_48k(rnnoise_chan_state_t *rc, float x, float mix)
{
    const float out_sample = rc->out_ring[rc->ring_pos];
    const float dry_sample = rc->dry_ring[rc->ring_pos];
    /* RNNoise overlap-add delays the wet signal by one more frame. */
    rc->dry_ring[rc->ring_pos] = rc->st ? rc->in_ring[rc->ring_pos] / 32767.0f : x;
    rc->in_ring[rc->ring_pos] = x * 32767.0f;
    rc->ring_pos++;

    if (rc->ring_pos >= CVP_RNNOISE_FRAME) {
        float processed[CVP_RNNOISE_FRAME];
        if (rc->st) {
            rc->last_vad = rnnoise_process_frame(rc->st, processed, rc->in_ring);
            for (int k = 0; k < CVP_RNNOISE_FRAME; k++) {
                rc->out_ring[k] = processed[k] / 32767.0f;
            }
        } else {
            memcpy(rc->out_ring, rc->dry_ring, sizeof(rc->out_ring));
            rc->last_vad = 1.0f;
        }
        rc->ring_pos = 0;
    }
    return dry_sample + mix * (out_sample - dry_sample);
}

static float run_rnnoise_block(cvp_dsp_t *dsp, float *const *samples, uint32_t num_frames, float mix)
{
    const uint32_t ch_count = dsp->channels;
    const uint32_t sr = dsp->sample_rate;
    if (sr == 48000) {
        for (uint32_t i = 0; i < num_frames; i++) {
            for (uint32_t c = 0; c < ch_count; c++) {
                if (samples[c]) {
                    samples[c][i] = rnnoise_step_48k(&dsp->rnn[c], samples[c][i], mix);
                }
            }
        }
    } else {
        /* Carry both interpolation histories across callbacks. Each input
         * sample advances 48000 ticks, each RNNoise sample consumes sr. */
        uint64_t phase = dsp->resamp_pos;
        for (uint32_t i = 0; i < num_frames; i++) {
            phase += 48000;
            while (phase >= sr) {
                phase -= sr;
                /* For exact 2:1 decimation average both samples in each pair. */
                float frac = sr == 96000 ? 0.5f : 1.0f - (float)phase / 48000.0f;
                for (uint32_t c = 0; c < ch_count; c++) {
                    float prev = dsp->resamp_last_in[c];
                    float curr = samples[c] ? samples[c][i] : 0.0f;
                    float x = prev + (curr - prev) * frac;
                    dsp->resamp_prev_out[c] = dsp->resamp_last_out[c];
                    dsp->resamp_last_out[c] = rnnoise_step_48k(&dsp->rnn[c], x, mix);
                }
            }
            /* Interpolate one 48 kHz sample behind, even on ticks with no new output. */
            float frac = (float)phase / (float)sr;
            for (uint32_t c = 0; c < ch_count; c++) {
                dsp->resamp_last_in[c] = samples[c] ? samples[c][i] : 0.0f;
                if (samples[c]) {
                    float prev = dsp->resamp_prev_out[c];
                    samples[c][i] = prev + (dsp->resamp_last_out[c] - prev) * frac;
                }
            }
        }
        dsp->resamp_pos = (uint32_t)phase;
    }
    /* A mic on a single channel of a stereo or surround layout must not be
     * diluted by the silent channels around it. */
    float vad_max = 0.0f;
    for (uint32_t c = 0; c < ch_count; c++) {
        if (dsp->rnn[c].last_vad > vad_max) vad_max = dsp->rnn[c].last_vad;
    }
    return vad_max;
}

static void push_scope_samples(cvp_dsp_t *dsp, float in_pk, float out_pk, uint32_t frames)
{
    if (in_pk > dsp->scope_in_accum) dsp->scope_in_accum = in_pk;
    if (out_pk > dsp->scope_out_accum) dsp->scope_out_accum = out_pk;
    dsp->scope_sample_accum += frames;

    const uint32_t window = dsp->sample_rate / 40;
    if (dsp->scope_sample_accum >= (window > 0 ? window : 1200)) {
        uint32_t idx = atomic_load_explicit(&dsp->telemetry.scope_write_idx, memory_order_relaxed);
        uint32_t slot = idx % CVP_SCOPE_POINTS;
        atomic_store_explicit(&dsp->telemetry.scope_in_db[slot], clampf(lin_to_db(dsp->scope_in_accum), -70.0f, 0.0f), memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.scope_out_db[slot], clampf(lin_to_db(dsp->scope_out_accum), -70.0f, 0.0f), memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.scope_write_idx, idx + 1, memory_order_release);
        dsp->scope_in_accum = 0.0f;
        dsp->scope_out_accum = 0.0f;
        dsp->scope_sample_accum = 0;
    }
}

void cvp_dsp_set_voice_bus_muted(cvp_dsp_t *dsp, bool muted)
{
    if (dsp) dsp->voice_bus_muted = muted;
}

void cvp_dsp_process(cvp_dsp_t *dsp, float *const *samples, uint32_t num_frames)
{
    if (!dsp || !samples || num_frames == 0)
        return;

    const uint32_t ch_count = dsp->channels;
    const float sr = (float)dsp->sample_rate;
    const cvp_params_t p = dsp->params;

    /* Keep invalid input out of recursive filters and the denoisers. */
    if (!p.bypass) {
        for (uint32_t c = 0; c < ch_count; c++) {
            float *buf = samples[c];
            if (!buf) continue;
            for (uint32_t i = 0; i < num_frames; i++)
                if (!isfinite(buf[i])) buf[i] = 0.0f;
        }
    }

    if (!p.bypass && ch_count >= 2 && samples[0] && samples[1]) {
        if (p.input_mode == CVP_INPUT_CH1_DUAL) {
            memcpy(samples[1], samples[0], num_frames * sizeof(float));
        } else if (p.input_mode == CVP_INPUT_CH2_DUAL) {
            memcpy(samples[0], samples[1], num_frames * sizeof(float));
        } else if (p.input_mode == CVP_INPUT_MONO_SUM) {
            float half = 0.5f;
            vDSP_vadd(samples[0], 1, samples[1], 1, samples[0], 1, num_frames);
            vDSP_vsmul(samples[0], 1, &half, samples[0], 1, num_frames);
            memcpy(samples[1], samples[0], num_frames * sizeof(float));
        }
    }

    if (fabsf(p.input_gain_db) > 0.05f && !p.bypass) {
        float trim = db_to_lin(p.input_gain_db);
        for (uint32_t c = 0; c < ch_count; c++) {
            if (samples[c]) vDSP_vsmul(samples[c], 1, &trim, samples[c], 1, num_frames);
        }
    }

    float block_in_peak = 0.0f;
    for (uint32_t c = 0; c < ch_count; c++) {
        if (!samples[c]) continue;
        float ch_pk = 0.0f;
        vDSP_maxmgv(samples[c], 1, &ch_pk, num_frames);
        if (isfinite(ch_pk) && ch_pk > block_in_peak) block_in_peak = ch_pk;
    }
    const float in_db_inst = lin_to_db(block_in_peak);
    dsp->meter_in_peak = (in_db_inst > dsp->meter_in_peak)
                             ? in_db_inst
                             : (dsp->meter_in_peak * 0.85f + in_db_inst * 0.15f);

    if (p.bypass) {
        push_scope_samples(dsp, block_in_peak, block_in_peak, num_frames);
        atomic_store_explicit(&dsp->telemetry.input_peak_db, dsp->meter_in_peak, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.output_peak_db, dsp->meter_in_peak, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.output_lufs_db, dsp->meter_in_peak - 3.0f, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.denoise_vad, 0.0f, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.deesser_gr_db, 0.0f, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.agc_gain_db, 0.0f, memory_order_relaxed);
        atomic_store_explicit(&dsp->telemetry.limiter_gr_db, 0.0f, memory_order_relaxed);
        atomic_fetch_add_explicit(&dsp->telemetry.processed_frames, num_frames, memory_order_relaxed);
        return;
    }

    const bool use_hpf = (p.hpf_hz > 1.0f);
    const bool use_warmth = (fabsf(p.eq_warmth_db) >= 0.05f);
    const bool use_mud = (fabsf(p.eq_mud_db) >= 0.05f);
    const bool use_pres = (fabsf(p.eq_presence_db) >= 0.05f);
    if (use_hpf || use_warmth || use_mud || use_pres) {
        for (uint32_t c = 0; c < ch_count; c++) {
            float *buf = samples[c];
            if (!buf) continue;
            for (uint32_t i = 0; i < num_frames; i++) {
                float x = buf[i];
                if (use_hpf) x = biquad_tick(&dsp->hpf[c], x);
                if (use_warmth) x = biquad_tick(&dsp->eq_warmth[c], x);
                if (use_mud) x = biquad_tick(&dsp->eq_mud[c], x);
                if (use_pres) x = biquad_tick(&dsp->eq_presence[c], x);
                buf[i] = x;
            }
        }
    }

    float vad_est = 1.0f;
    if (p.denoise_enabled && p.denoise_mix > 0.001f) {
        bool apple_ok = cvp_apple_ai_is_available(dsp->apple_ai);
        if (p.ai_engine == CVP_AI_APPLE_ANE && apple_ok) {
            if (!cvp_apple_ai_process(dsp->apple_ai, samples, num_frames, p.denoise_mix, true)) {
                vad_est = run_rnnoise_block(dsp, samples, num_frames, p.denoise_mix);
            } else {
                float pk = 0.0f;
                for (uint32_t c = 0; c < ch_count; c++) {
                    if (samples[c]) {
                        float cp = 0.0f;
                        vDSP_maxmgv(samples[c], 1, &cp, num_frames);
                        if (cp > pk) pk = cp;
                    }
                }
                float db = lin_to_db(pk);
                vad_est = clampf((db - (p.gate_threshold_db - 4.0f)) / 18.0f, 0.0f, 1.0f);
            }
        } else if (p.ai_engine == CVP_AI_HYBRID && apple_ok) {
            cvp_apple_ai_process(dsp->apple_ai, samples, num_frames, p.denoise_mix * 0.75f, true);
            vad_est = run_rnnoise_block(dsp, samples, num_frames, p.denoise_mix * 0.55f);
        } else {
            vad_est = run_rnnoise_block(dsp, samples, num_frames, p.denoise_mix);
        }
    }

    const float gate_open_lin = db_to_lin(p.gate_threshold_db);
    const float gate_close_lin = db_to_lin(p.gate_threshold_db - 4.0f);
    const float gate_att = 1.0f - expf(-1.0f / (0.004f * sr));
    const float gate_rel = 1.0f - expf(-1.0f / (0.140f * sr));
    const int gate_hold_max = (int)(0.140f * sr);

    const float deess_att = 1.0f - expf(-1.0f / (0.003f * sr));
    const float deess_rel = 1.0f - expf(-1.0f / (0.060f * sr));
    const float deess_min_db = -9.0f * p.deesser_amount;

    float agc_att_ms = 220.0f, agc_rel_ms = 650.0f;
    if (p.agc_speed == CVP_AGC_FAST) { agc_att_ms = 90.0f; agc_rel_ms = 280.0f; }
    else if (p.agc_speed == CVP_AGC_SLOW) { agc_att_ms = 450.0f; agc_rel_ms = 1200.0f; }
    const float rms_coeff = 1.0f - expf(-1.0f / (0.300f * sr));
    const float agc_att_c = 1.0f - expf(-1.0f / ((agc_att_ms * 0.001f) * sr));
    const float agc_rel_c = 1.0f - expf(-1.0f / ((agc_rel_ms * 0.001f) * sr));
    const float agc_min_lin = db_to_lin(-p.agc_max_cut_db);
    const float agc_max_lin = db_to_lin(p.agc_max_boost_db);
    const float agc_gate_lin = db_to_lin(p.agc_gate_db);
    const float agc_gate_sq_val = agc_gate_lin * agc_gate_lin;

    const float ceiling_lin = db_to_lin(p.limiter_ceiling_db);
    const float lim_rel_c = 1.0f - expf(-1.0f / ((p.limiter_release_ms * 0.001f) * sr));
    const int la_len = dsp->lim.lookahead_samples;

    float block_out_peak = 0.0f;
    float block_min_lim_gain = 1.0f;
    float block_min_deess_db = 0.0f;
    bool block_voice_active = false;

    for (uint32_t i = 0; i < num_frames; i++) {
        float abs_max = 0.0f;
        float sib_abs = 0.0f;

        for (uint32_t c = 0; c < ch_count; c++) {
            float s = samples[c] ? samples[c][i] : 0.0f;
            float a = fabsf(s);
            if (a > abs_max) abs_max = a;
            if (p.deesser_enabled && p.deesser_amount > 0.01f) {
                float hf = fabsf(biquad_tick(&dsp->deess_sc_hpf[c], s));
                if (hf > sib_abs) sib_abs = hf;
            }
        }

        float g_gain = 1.0f;
        if (p.gate_enabled) {
            dsp->gate_env = dsp->gate_env * 0.995f + abs_max * 0.005f;
            if (abs_max >= gate_open_lin || dsp->gate_env >= gate_open_lin) {
                dsp->gate_hold_samples = gate_hold_max;
            } else if (dsp->gate_hold_samples > 0 && dsp->gate_env >= gate_close_lin * 0.5f) {
                dsp->gate_hold_samples--;
            } else if (dsp->gate_hold_samples > 0) {
                dsp->gate_hold_samples--;
            }
            float target_g = (dsp->gate_hold_samples > 0) ? 1.0f : 0.025f;
            float c_g = (target_g > dsp->gate_gain) ? gate_att : gate_rel;
            dsp->gate_gain += c_g * (target_g - dsp->gate_gain);
            g_gain = dsp->gate_gain;
        }

        float target_deess_db = 0.0f;
        if (p.deesser_enabled && p.deesser_amount > 0.01f) {
            dsp->deess_bb_env += 0.002f * (abs_max - dsp->deess_bb_env);
            dsp->deess_sib_env += ((sib_abs > dsp->deess_sib_env) ? deess_att : deess_rel) * (sib_abs - dsp->deess_sib_env);
            if (dsp->deess_sib_env > 0.004f && dsp->deess_sib_env > dsp->deess_bb_env * 0.28f) {
                float excess = clampf((dsp->deess_sib_env / (dsp->deess_bb_env + 1e-4f) - 0.28f) * 2.2f, 0.0f, 1.0f);
                target_deess_db = deess_min_db * excess;
            }
            dsp->deess_gr_db += ((target_deess_db < dsp->deess_gr_db) ? deess_att : deess_rel) * (target_deess_db - dsp->deess_gr_db);
            if (dsp->deess_gr_db < block_min_deess_db) block_min_deess_db = dsp->deess_gr_db;
            if ((i & 15) == 0 && fabsf(dsp->deess_gr_db) > 0.05f) {
                for (uint32_t c = 0; c < ch_count; c++) {
                    biquad_high_shelf(&dsp->deess_cut_shelf[c], sr, 6500.0f, dsp->deess_gr_db, 0.9f);
                }
            }
        } else {
            dsp->deess_gr_db = 0.0f;
        }

        float k_sq_sum = 0.0f;
        for (uint32_t c = 0; c < ch_count; c++) {
            float x = (samples[c] ? samples[c][i] : 0.0f) * g_gain;
            if (p.deesser_enabled && fabsf(dsp->deess_gr_db) > 0.05f) {
                x = biquad_tick(&dsp->deess_cut_shelf[c], x);
            }
            if (samples[c]) samples[c][i] = x;

            float kw = biquad_tick(&dsp->k_hpf[c], biquad_tick(&dsp->k_shelf[c], x));
            k_sq_sum += kw * kw;
        }
        float k_mono_sq = k_sq_sum / (float)ch_count;

        if (p.agc_enabled) {
            dsp->agc_rms_sq += rms_coeff * (k_mono_sq - dsp->agc_rms_sq);
            const bool voice_present = (dsp->agc_rms_sq >= agc_gate_sq_val) && (!p.denoise_enabled || vad_est >= 0.15f);
            if (voice_present) {
                block_voice_active = true;
                float cur_lufs = -0.691f + 10.0f * log10f(dsp->agc_rms_sq > 1e-12f ? dsp->agc_rms_sq : 1e-12f);
                float desired_db = clampf(p.agc_target_db - cur_lufs, -p.agc_max_cut_db, p.agc_max_boost_db);
                float desired_lin = clampf(db_to_lin(desired_db), agc_min_lin, agc_max_lin);
                float c_agc = (desired_lin < dsp->agc_gain_lin) ? agc_att_c : agc_rel_c;
                dsp->agc_gain_lin += c_agc * (desired_lin - dsp->agc_gain_lin);
            }
        } else {
            dsp->agc_gain_lin += 0.01f * (1.0f - dsp->agc_gain_lin);
            if (k_mono_sq >= agc_gate_sq_val && (!p.denoise_enabled || vad_est >= 0.15f)) {
                block_voice_active = true;
            }
        }

        float peak_ahead = 0.0f;
        for (uint32_t c = 0; c < ch_count; c++) {
            float x = (samples[c] ? samples[c][i] : 0.0f) * dsp->agc_gain_lin;
            dsp->lim.delay_buf[c][dsp->lim.write_pos] = x;

            float prev = dsp->lim.prev_sample[c];
            dsp->lim.prev_sample[c] = x;
            float mid = 0.5f * (prev + x);
            float p1 = fabsf(x), p2 = fabsf(mid);
            float tp = p1 > p2 ? p1 : p2;
            if (tp > peak_ahead) peak_ahead = tp;
        }

        float lim_gain = 1.0f;
        if (p.limiter_enabled) {
            float req_gain = (peak_ahead > ceiling_lin) ? (ceiling_lin / peak_ahead) : 1.0f;
            if (req_gain < dsp->lim.env_gain) {
                dsp->lim.env_gain += (1.0f / (float)(la_len > 0 ? la_len : 1)) * 4.0f * (req_gain - dsp->lim.env_gain);
                if (req_gain < dsp->lim.env_gain && dsp->lim.env_gain * peak_ahead > ceiling_lin) {
                    dsp->lim.env_gain = req_gain;
                }
            } else {
                dsp->lim.env_gain += lim_rel_c * (1.0f - dsp->lim.env_gain);
            }
            lim_gain = clampf(dsp->lim.env_gain, 0.001f, 1.0f);
            if (lim_gain < block_min_lim_gain) block_min_lim_gain = lim_gain;
        }

        int read_pos = dsp->lim.write_pos - la_len;
        if (read_pos < 0) read_pos += CVP_LOOKAHEAD_MAX;

        float out_k_sq = 0.0f;
        for (uint32_t c = 0; c < ch_count; c++) {
            if (!samples[c]) continue;
            float delayed = p.limiter_enabled ? dsp->lim.delay_buf[c][read_pos] : dsp->lim.delay_buf[c][dsp->lim.write_pos];
            float y = delayed * lim_gain;
            if (p.limiter_enabled) {
                if (y > ceiling_lin) y = ceiling_lin;
                else if (y < -ceiling_lin) y = -ceiling_lin;
            }
            samples[c][i] = y;
            float ay = fabsf(y);
            if (ay > block_out_peak) block_out_peak = ay;
            out_k_sq += (y * y);
        }
        dsp->meter_lufs_sq += rms_coeff * ((out_k_sq / (float)ch_count) - dsp->meter_lufs_sq);

        dsp->lim.write_pos++;
        if (dsp->lim.write_pos >= CVP_LOOKAHEAD_MAX) dsp->lim.write_pos = 0;
    }

    push_scope_samples(dsp, block_in_peak, block_out_peak, num_frames);

    const float out_peak_db = lin_to_db(block_out_peak);
    dsp->meter_out_peak = (out_peak_db > dsp->meter_out_peak)
                              ? out_peak_db
                              : (dsp->meter_out_peak * 0.85f + out_peak_db * 0.15f);
    const float out_lufs_db = -0.691f + 10.0f * log10f(dsp->meter_lufs_sq > 1e-12f ? dsp->meter_lufs_sq : 1e-12f);
    const float gr_db = lin_to_db(block_min_lim_gain);
    dsp->meter_gr_db = (gr_db < dsp->meter_gr_db) ? gr_db : (dsp->meter_gr_db * 0.82f + gr_db * 0.18f);

    atomic_store_explicit(&dsp->telemetry.input_peak_db, dsp->meter_in_peak, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.output_peak_db, dsp->meter_out_peak, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.output_lufs_db, clampf(out_lufs_db, -70.0f, 0.0f), memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.denoise_vad, vad_est, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.deesser_gr_db, block_min_deess_db, memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.agc_gain_db, lin_to_db(dsp->agc_gain_lin), memory_order_relaxed);
    atomic_store_explicit(&dsp->telemetry.limiter_gr_db, dsp->meter_gr_db, memory_order_relaxed);
    atomic_fetch_add_explicit(&dsp->telemetry.processed_frames, num_frames, memory_order_relaxed);

    /* A silent or bypassed source must not cancel another source's speech. */
    if (block_voice_active && !dsp->voice_bus_muted) {
        atomic_store_explicit(&g_bus_last_active_ns, monotonic_ns(), memory_order_relaxed);
    }
}

struct cvp_duck_dsp {
    uint32_t sample_rate;
    cvp_duck_params_t params;
    float current_gain;
};

void cvp_duck_params_default(cvp_duck_params_t *p)
{
    if (!p) return;
    p->enabled = true;
    p->depth_db = -8.0f;
    p->attack_ms = 35.0f;
    p->release_ms = 450.0f;
}

cvp_duck_dsp_t *cvp_duck_create(uint32_t sample_rate)
{
    cvp_duck_dsp_t *d = (cvp_duck_dsp_t *)calloc(1, sizeof(cvp_duck_dsp_t));
    if (!d) return NULL;
    cvp_duck_params_default(&d->params);
    d->sample_rate = sample_rate > 0 ? sample_rate : 48000;
    d->current_gain = 1.0f;
    return d;
}

void cvp_duck_destroy(cvp_duck_dsp_t *d)
{
    free(d);
}

void cvp_duck_configure(cvp_duck_dsp_t *d, uint32_t sample_rate)
{
    if (d && sample_rate > 0) d->sample_rate = sample_rate;
}

void cvp_duck_set_params(cvp_duck_dsp_t *d, const cvp_duck_params_t *p)
{
    if (!d || !p) return;
    d->params.enabled = p->enabled;
    d->params.depth_db = clampf(p->depth_db, -24.0f, -0.5f);
    d->params.attack_ms = clampf(p->attack_ms, 5.0f, 300.0f);
    d->params.release_ms = clampf(p->release_ms, 80.0f, 2000.0f);
}

float cvp_duck_process(cvp_duck_dsp_t *d, float *const *samples, uint32_t channels, uint32_t num_frames)
{
    if (!d || !samples || num_frames == 0 || !d->params.enabled)
        return 0.0f;

    bool speaking = cvp_shared_voice_is_speaking();
    float target = speaking ? db_to_lin(d->params.depth_db) : 1.0f;
    float sr = (float)(d->sample_rate > 0 ? d->sample_rate : 48000);
    float c_att = 1.0f - expf(-1.0f / ((d->params.attack_ms * 0.001f) * sr));
    float c_rel = 1.0f - expf(-1.0f / ((d->params.release_ms * 0.001f) * sr));
    float coeff = (target < d->current_gain) ? c_att : c_rel;

    for (uint32_t i = 0; i < num_frames; i++) {
        d->current_gain += coeff * (target - d->current_gain);
        for (uint32_t ch = 0; ch < channels && ch < CVP_MAX_CHANNELS; ch++) {
            if (samples[ch]) samples[ch][i] *= d->current_gain;
        }
    }
    return lin_to_db(d->current_gain);
}
