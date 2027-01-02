/* Exercise the filter callbacks directly with real libobs and no GUI. */
#include "../src/obs_plugin.c"
#include <assert.h>

static void *read_meter(void *unused)
{
    for (int i = 0; i < 5000; i++) {
        cvp_telemetry_snapshot_t snap;
        assert(cvp_bridge_get_telemetry(0, &snap));
        assert((snap.sample_rate == 48000 && snap.channels == 2) ||
               (snap.sample_rate == 44100 && snap.channels == 1));
    }
    return NULL;
}

int main(void)
{
    assert(obs_startup("en-US", NULL, NULL));
    obs_register_source(&cvp_filter_info);
    obs_register_source(&cvp_duck_filter_info);
    assert(!obs_get_audio());
    obs_source_t *voice = obs_source_create(CVP_FILTER_ID, "Voice", NULL, NULL);
    obs_source_t *duck = obs_source_create(CVP_DUCK_FILTER_ID, "Duck", NULL, NULL);
    assert(voice && duck);
    obs_properties_t *props = obs_source_properties(duck);
    assert(props && obs_properties_get(props, "depth_db"));
    obs_properties_destroy(props);

    cvp_telemetry_snapshot_t snap;
    assert(cvp_bridge_get_telemetry(0, &snap));
    assert(snap.sample_rate == 48000 && snap.channels == 2);

    struct obs_audio_info fmt = {.samples_per_sec = 44100, .speakers = SPEAKERS_MONO};
    assert(obs_reset_audio(&fmt));
    float mono[512] = {0};
    struct obs_audio_data frame = {.frames = 512, .data = {(uint8_t *)mono}};
    pthread_mutex_lock(&g_reg_lock);
    cvp_instance_t *inst = find_instance_locked(0);
    pthread_mutex_unlock(&g_reg_lock);
    assert(inst);
    pthread_t reader;
    assert(pthread_create(&reader, NULL, read_meter, NULL) == 0);
    cvp_filter_audio(inst, &frame);
    assert(pthread_join(reader, NULL) == 0);
    assert(cvp_bridge_get_telemetry(0, &snap));
    assert(snap.sample_rate == 44100 && snap.channels == 1 && snap.processed_frames == 512);

    cvp_params_t p, out;
    assert(cvp_bridge_get_params(inst->id, &p));
    p.input_mode = CVP_INPUT_CH2_DUAL;
    p.input_gain_db = 6.0f;
    assert(cvp_bridge_apply_params(inst->id, &p));
    assert(cvp_bridge_apply_preset(inst->id, 1));
    assert(cvp_bridge_get_params(inst->id, &out));
    assert(out.input_mode == CVP_INPUT_CH2_DUAL && out.input_gain_db == 6.0f);
    assert(out.agc_max_boost_db == 20.0f && !out.bypass);
    assert(cvp_bridge_apply_preset(inst->id, 4));
    assert(cvp_bridge_get_params(inst->id, &out));
    assert(out.bypass && out.agc_max_boost_db == 20.0f && out.input_mode == CVP_INPUT_CH2_DUAL);

    obs_source_release(voice);
    obs_source_release(duck);
    obs_shutdown();
    return 0;
}
