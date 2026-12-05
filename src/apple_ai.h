#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cvp_apple_ai cvp_apple_ai_t;

cvp_apple_ai_t *cvp_apple_ai_create(uint32_t sample_rate, uint32_t channels);
void cvp_apple_ai_destroy(cvp_apple_ai_t *ai);
void cvp_apple_ai_configure(cvp_apple_ai_t *ai, uint32_t sample_rate, uint32_t channels);
void cvp_apple_ai_reset(cvp_apple_ai_t *ai);
bool cvp_apple_ai_is_available(const cvp_apple_ai_t *ai);

/* Process planar float buffers in-place via Apple AUSoundIsolation (mix 0..1, hq_voice=true uses macOS 15+ HighQualityVoice). */
bool cvp_apple_ai_process(cvp_apple_ai_t *ai, float *const *samples, uint32_t num_frames, float mix_01, bool hq_voice);

#ifdef __cplusplus
}
#endif
