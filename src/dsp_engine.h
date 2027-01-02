#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CVP_MAX_CHANNELS 8
#define CVP_RNNOISE_FRAME 480
#define CVP_LOOKAHEAD_MAX 256
#define CVP_SCOPE_POINTS 120

typedef enum cvp_input_mode {
    CVP_INPUT_STEREO = 0,
    CVP_INPUT_CH1_DUAL = 1,
    CVP_INPUT_CH2_DUAL = 2,
    CVP_INPUT_MONO_SUM = 3,
} cvp_input_mode_t;

typedef enum cvp_ai_engine {
    CVP_AI_RNNOISE = 0,
    CVP_AI_APPLE_ANE = 1,
    CVP_AI_HYBRID = 2,
} cvp_ai_engine_t;

typedef enum cvp_agc_speed {
    CVP_AGC_SLOW = 0,
    CVP_AGC_BROADCAST = 1,
    CVP_AGC_FAST = 2,
} cvp_agc_speed_t;

typedef struct cvp_params {
    bool bypass;

    /* Stage 0: Input Routing & Trim (Audient iD14 friendly) */
    int input_mode;       /* cvp_input_mode_t */
    float input_gain_db;  /* -12 .. +18 dB */

    /* Stage 1: Pre-HPF & 3-Band Broadcast Voice EQ */
    float hpf_hz;         /* 0 = off, else 40..150 Hz */
    float eq_warmth_db;   /* -6 .. +9 dB @ 180 Hz */
    float eq_mud_db;      /* -9 .. +6 dB @ 350 Hz */
    float eq_presence_db; /* -6 .. +9 dB @ 3.5 kHz */

    /* Stage 2: Dual-Engine AI Denoise & Noise Gate */
    bool denoise_enabled;
    int ai_engine;        /* cvp_ai_engine_t */
    float denoise_mix;    /* 0.0 .. 1.0 */
    bool gate_enabled;
    float gate_threshold_db; /* -70 .. -25 dBFS */

    /* Stage 3: Cantonese Dynamic De-Esser */
    bool deesser_enabled;
    float deesser_amount; /* 0.0 .. 1.0 */

    /* Stage 4: BS.1770 Smart Auto Gain (AGC / Leveler) */
    bool agc_enabled;
    float agc_target_db;    /* -24 .. -10 LUFS */
    float agc_max_boost_db; /* 0 .. +24 dB */
    float agc_max_cut_db;   /* 0 .. +18 dB */
    float agc_gate_db;      /* -65 .. -30 dBFS silence freeze */
    int agc_speed;          /* cvp_agc_speed_t */

    /* Stage 5: Lookahead True-Peak Limiter */
    bool limiter_enabled;
    float limiter_ceiling_db; /* -6.0 .. -0.1 dBTP */
    float limiter_release_ms; /* 20 .. 300 ms */
} cvp_params_t;

typedef struct cvp_telemetry {
    _Atomic float input_peak_db;
    _Atomic float output_peak_db;
    _Atomic float output_lufs_db;
    _Atomic float denoise_vad;
    _Atomic float deesser_gr_db; /* <= 0.0 dB */
    _Atomic float agc_gain_db;
    _Atomic float limiter_gr_db; /* <= 0.0 dB */
    _Atomic uint64_t processed_frames;
    _Atomic bool apple_ai_ready;
    _Atomic uint32_t scope_write_idx;
    _Atomic float scope_in_db[CVP_SCOPE_POINTS];
    _Atomic float scope_out_db[CVP_SCOPE_POINTS];
} cvp_telemetry_t;

typedef struct cvp_dsp cvp_dsp_t;

void cvp_params_default(cvp_params_t *p);
void cvp_params_preset(cvp_params_t *p, int preset_id);

cvp_dsp_t *cvp_dsp_create(uint32_t sample_rate, uint32_t channels);
void cvp_dsp_destroy(cvp_dsp_t *dsp);
void cvp_dsp_reset(cvp_dsp_t *dsp);
void cvp_dsp_configure(cvp_dsp_t *dsp, uint32_t sample_rate, uint32_t channels);
void cvp_dsp_set_params(cvp_dsp_t *dsp, const cvp_params_t *params);
void cvp_dsp_get_params(const cvp_dsp_t *dsp, cvp_params_t *out_params);
const cvp_telemetry_t *cvp_dsp_telemetry(const cvp_dsp_t *dsp);

void cvp_dsp_process(cvp_dsp_t *dsp, float *const *samples, uint32_t num_frames);
/* Keep processing, but stop this instance from triggering BGM ducking. */
void cvp_dsp_set_voice_bus_muted(cvp_dsp_t *dsp, bool muted);

/* Cross-source BGM Auto-Ducking companion DSP */
typedef struct cvp_duck_params {
    bool enabled;
    float depth_db;    /* -24 .. -1 dB */
    float attack_ms;   /* 10 .. 200 ms */
    float release_ms;  /* 100 .. 1500 ms */
} cvp_duck_params_t;

typedef struct cvp_duck_dsp cvp_duck_dsp_t;

void cvp_duck_params_default(cvp_duck_params_t *p);
cvp_duck_dsp_t *cvp_duck_create(uint32_t sample_rate);
void cvp_duck_destroy(cvp_duck_dsp_t *d);
void cvp_duck_configure(cvp_duck_dsp_t *d, uint32_t sample_rate);
void cvp_duck_set_params(cvp_duck_dsp_t *d, const cvp_duck_params_t *p);
float cvp_duck_process(cvp_duck_dsp_t *d, float *const *samples, uint32_t channels, uint32_t num_frames);

bool cvp_shared_voice_is_speaking(void);

#ifdef __cplusplus
}
#endif
