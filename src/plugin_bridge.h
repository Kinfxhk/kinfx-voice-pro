#pragma once

#include "dsp_engine.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cvp_instance_info {
    uint64_t id;
    char label[256];
    char parent_name[128];
    char filter_name[128];
    bool bypass;
} cvp_instance_info_t;

typedef struct cvp_audio_source_info {
    char name[128];
    char source_id[64];
    bool has_filter;
    bool has_duck_filter;
} cvp_audio_source_info_t;

typedef struct cvp_telemetry_snapshot {
    float input_peak_db;
    float output_peak_db;
    float output_lufs_db;
    float denoise_vad;
    float deesser_gr_db;
    float agc_gain_db;
    float limiter_gr_db;
    uint64_t processed_frames;
    uint32_t sample_rate;
    uint32_t channels;
    bool apple_ai_ready;
    bool voice_ducking_active;
    bool valid;
    float scope_in_db[CVP_SCOPE_POINTS];
    float scope_out_db[CVP_SCOPE_POINTS];
} cvp_telemetry_snapshot_t;

/* Bridge API called by panel_ui.mm */
size_t cvp_bridge_list_instances(cvp_instance_info_t *out, size_t max_count);
bool cvp_bridge_get_params(uint64_t inst_id, cvp_params_t *out_params);
bool cvp_bridge_apply_params(uint64_t inst_id, const cvp_params_t *params);
bool cvp_bridge_apply_preset(uint64_t inst_id, int preset_id);
bool cvp_bridge_get_telemetry(uint64_t inst_id, cvp_telemetry_snapshot_t *out_snap);
size_t cvp_bridge_list_audio_sources(cvp_audio_source_info_t *out, size_t max_count);
uint64_t cvp_bridge_attach_to_source(const char *source_name);
bool cvp_bridge_attach_duck_to_source(const char *source_name, float depth_db);

/* UI callbacks implemented in panel_ui.mm */
void cvp_panel_show(uint64_t preferred_inst_id);
void cvp_panel_refresh(uint64_t changed_inst_id);
void cvp_panel_shutdown(void);

#ifdef __cplusplus
}
#endif
