#include "../src/dsp_engine.h"

#include <assert.h>
#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

static float rms_db(const float *buf, int n)
{
    double sum = 0.0;
    for (int i = 0; i < n; i++) {
        sum += (double)buf[i] * (double)buf[i];
    }
    double r = sqrt(sum / (double)n);
    return (float)(20.0 * log10(r > 1e-9 ? r : 1e-9));
}

static float peak_lin(const float *buf, int n)
{
    float p = 0.0f;
    for (int i = 0; i < n; i++) {
        float a = fabsf(buf[i]);
        if (a > p)
            p = a;
    }
    return p;
}

static void test_soft_voice_auto_boost_and_limiter_ceiling(void)
{
    cvp_dsp_t *dsp = cvp_dsp_create(48000, 2);
    assert(dsp != NULL);

    cvp_params_t p;
    cvp_params_default(&p);
    p.denoise_enabled = false;
    p.deesser_enabled = false;
    p.eq_warmth_db = 0.0f;
    p.eq_mud_db = 0.0f;
    p.eq_presence_db = 0.0f;
    p.agc_target_db = -16.0f;
    p.agc_max_boost_db = 18.0f;
    p.agc_speed = CVP_AGC_FAST;
    p.limiter_ceiling_db = -1.0f;
    cvp_dsp_set_params(dsp, &p);

    const uint32_t blk = 480;
    float l[480], r[480];
    float *planes[2] = {l, r};

    const float amp = powf(10.0f, -34.0f / 20.0f);
    for (int b = 0; b < 250; b++) {
        for (uint32_t i = 0; i < blk; i++) {
            float t = (float)(b * blk + i) / 48000.0f;
            float s = amp * (0.7f * sinf(2.0f * 3.1415926f * 220.0f * t) + 0.3f * sinf(2.0f * 3.1415926f * 440.0f * t));
            l[i] = s;
            r[i] = s;
        }
        cvp_dsp_process(dsp, planes, blk);
    }
    float tail_rms = rms_db(l, blk);
    const cvp_telemetry_t *tel = cvp_dsp_telemetry(dsp);
    float agc_gain = atomic_load(&tel->agc_gain_db);
    printf("[test_soft_voice] input=-37dBFS -> output_rms=%.2f dBFS, agc_gain=%+.2f dB\n", tail_rms, agc_gain);
    assert(agc_gain > 10.0f);
    assert(tail_rms > -22.0f && tail_rms <= -12.0f);

    const float ceil_lin = powf(10.0f, -1.0f / 20.0f);
    float max_out = 0.0f;
    for (int b = 0; b < 50; b++) {
        for (uint32_t i = 0; i < blk; i++) {
            float t = (float)(b * blk + i) / 48000.0f;
            float s = 1.6f * sinf(2.0f * 3.1415926f * 520.0f * t);
            l[i] = s;
            r[i] = s;
        }
        cvp_dsp_process(dsp, planes, blk);
        float pk = peak_lin(l, blk);
        if (pk > max_out) max_out = pk;
    }
    printf("[test_loud_shout] max_out=%.5f (ceiling=%.5f)\n", max_out, ceil_lin);
    assert(max_out <= ceil_lin + 1e-5f);

    cvp_dsp_destroy(dsp);
}

static void test_apple_neural_engine_and_id14_ch1_and_ducking(void)
{
    cvp_dsp_t *dsp = cvp_dsp_create(48000, 2);
    assert(dsp != NULL);
    const cvp_telemetry_t *tel = cvp_dsp_telemetry(dsp);
    bool apple_ok = atomic_load(&tel->apple_ai_ready);
    printf("[test_apple_ai] AUSoundIsolation ready=%s\n", apple_ok ? "YES" : "NO");
    assert(apple_ok);

    cvp_params_t p;
    cvp_params_default(&p);
    p.input_mode = CVP_INPUT_CH1_DUAL; /* Audient iD14 Ch1 only -> dual mono */
    p.ai_engine = CVP_AI_APPLE_ANE;
    p.denoise_mix = 0.85f;
    p.deesser_enabled = true;
    p.deesser_amount = 0.7f;
    cvp_dsp_set_params(dsp, &p);

    cvp_duck_dsp_t *duck = cvp_duck_create(48000);
    cvp_duck_params_t dp;
    cvp_duck_params_default(&dp);
    dp.depth_db = -9.0f;
    dp.attack_ms = 20.0f;
    cvp_duck_set_params(duck, &dp);

    const uint32_t blk = 512;
    float l[512], r[512], bgm_l[512], bgm_r[512];
    float *planes[2] = {l, r};
    float *bgm[2] = {bgm_l, bgm_r};

    /* Simulate Audient iD14 Ch1-only speech (-18 dBFS) + 7kHz sibilance */
    float duck_db = 0.0f;
    for (int b = 0; b < 60; b++) {
        for (uint32_t i = 0; i < blk; i++) {
            float t = (float)(b * blk + i) / 48000.0f;
            l[i] = 0.14f * sinf(2.0f * 3.1415926f * 190.0f * t) + 0.08f * sinf(2.0f * 3.1415926f * 6800.0f * t);
            r[i] = 0.0f; /* Ch2 silent! */
            bgm_l[i] = 0.25f * sinf(2.0f * 3.1415926f * 110.0f * t);
            bgm_r[i] = bgm_l[i];
        }
        cvp_dsp_process(dsp, planes, blk);
        duck_db = cvp_duck_process(duck, bgm, 2, blk);
        for (uint32_t i = 0; i < blk; i++) {
            assert(isfinite(l[i]) && isfinite(r[i]));
        }
    }
    /* Both Ch1 and Ch2 must carry mirrored voice, and BGM must be ducked! */
    assert(peak_lin(r, blk) > 0.01f);
    assert(cvp_shared_voice_is_speaking());
    printf("[test_apple_ai+duck] Ch2_peak=%.4f, BGM duck_db=%.2f dB\n", peak_lin(r, blk), duck_db);
    assert(duck_db < -4.0f);

    cvp_duck_destroy(duck);
    cvp_dsp_destroy(dsp);
}

static void test_silence_freeze_and_rnnoise_44100_resampler(void)
{
    cvp_dsp_t *dsp = cvp_dsp_create(44100, 2);
    assert(dsp != NULL);

    cvp_params_t p;
    cvp_params_default(&p);
    p.ai_engine = CVP_AI_RNNOISE;
    p.denoise_enabled = true;
    p.denoise_mix = 0.85f;
    p.agc_enabled = true;
    p.agc_gate_db = -48.0f;
    cvp_dsp_set_params(dsp, &p);

    const uint32_t blk = 441;
    float l[441], r[441];
    float *planes[2] = {l, r};

    const float hum_amp = powf(10.0f, -60.0f / 20.0f);
    for (int b = 0; b < 100; b++) {
        for (uint32_t i = 0; i < blk; i++) {
            float t = (float)(b * blk + i) / 44100.0f;
            float s = hum_amp * sinf(2.0f * 3.1415926f * 50.0f * t);
            l[i] = s;
            r[i] = s;
        }
        cvp_dsp_process(dsp, planes, blk);
        for (uint32_t i = 0; i < blk; i++) {
            assert(isfinite(l[i]) && isfinite(r[i]));
        }
    }
    const cvp_telemetry_t *tel = cvp_dsp_telemetry(dsp);
    float agc_gain = atomic_load(&tel->agc_gain_db);
    float out_rms = rms_db(l, blk);
    printf("[test_silence_44k] agc_gain=%+.2f dB (frozen near 0), out_rms=%.2f dBFS\n", agc_gain, out_rms);
    assert(fabsf(agc_gain) < 0.5f);
    assert(out_rms < -65.0f);

    cvp_dsp_destroy(dsp);
}

int main(void)
{
    test_soft_voice_auto_boost_and_limiter_ceiling();
    test_apple_neural_engine_and_id14_ch1_and_ducking();
    test_silence_freeze_and_rnnoise_44100_resampler();
    printf("ALL V2.0 DSP + APPLE ANE + DUCKING TESTS PASSED!\n");
    return 0;
}
