#include "plugin_bridge.h"

#include <obs-frontend-api.h>
#include <obs-module.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

OBS_DECLARE_MODULE()

#define CVP_FILTER_ID "kinfx_voice_pro_filter"
#define CVP_LEGACY_FILTER_ID "cantovoice_pro_filter"
#define CVP_DUCK_FILTER_ID "kinfx_bgm_duck_filter"
#define CVP_MAX_INSTANCES 32

typedef struct cvp_audio_format {
    uint32_t sample_rate;
    uint32_t channels;
} cvp_audio_format_t;

static cvp_audio_format_t current_audio_format(void)
{
    struct obs_audio_info info;
    if (!obs_get_audio_info(&info))
        return (cvp_audio_format_t){48000, 2};
    uint32_t ch = get_audio_channels(info.speakers);
    return (cvp_audio_format_t){info.samples_per_sec ? info.samples_per_sec : 48000, ch ? ch : 2};
}

typedef struct cvp_instance {
    uint64_t id;
    obs_source_t *context;
    cvp_dsp_t *dsp;
    pthread_mutex_t dsp_lock;
    _Atomic(cvp_audio_format_t) format;
    char parent_name[128];
    char filter_name[128];
} cvp_instance_t;

static pthread_mutex_t g_reg_lock = PTHREAD_MUTEX_INITIALIZER;
static cvp_instance_t *g_instances[CVP_MAX_INSTANCES];
static uint64_t g_next_id = 1;

static void register_instance(cvp_instance_t *inst)
{
    pthread_mutex_lock(&g_reg_lock);
    for (int i = 0; i < CVP_MAX_INSTANCES; i++) {
        if (g_instances[i] == NULL) {
            g_instances[i] = inst;
            break;
        }
    }
    pthread_mutex_unlock(&g_reg_lock);
}

static void unregister_instance(cvp_instance_t *inst)
{
    pthread_mutex_lock(&g_reg_lock);
    for (int i = 0; i < CVP_MAX_INSTANCES; i++) {
        if (g_instances[i] == inst) {
            g_instances[i] = NULL;
            break;
        }
    }
    pthread_mutex_unlock(&g_reg_lock);
}

static cvp_instance_t *find_instance_locked(uint64_t id)
{
    for (int i = 0; i < CVP_MAX_INSTANCES; i++) {
        if (g_instances[i] && (id == 0 || g_instances[i]->id == id)) {
            return g_instances[i];
        }
    }
    return NULL;
}

static void read_settings_into_params(obs_data_t *s, cvp_params_t *p)
{
    cvp_params_default(p);
    if (!s)
        return;
    p->bypass = obs_data_get_bool(s, "bypass");
    p->input_mode = (int)obs_data_get_int(s, "input_mode");
    p->input_gain_db = (float)obs_data_get_double(s, "input_gain_db");
    p->hpf_hz = (float)obs_data_get_double(s, "hpf_hz");
    p->eq_warmth_db = (float)obs_data_get_double(s, "eq_warmth_db");
    p->eq_mud_db = (float)obs_data_get_double(s, "eq_mud_db");
    p->eq_presence_db = (float)obs_data_get_double(s, "eq_presence_db");

    p->denoise_enabled = obs_data_get_bool(s, "denoise_enabled");
    p->ai_engine = (int)obs_data_get_int(s, "ai_engine");
    p->denoise_mix = (float)obs_data_get_double(s, "denoise_mix");
    p->gate_enabled = obs_data_get_bool(s, "gate_enabled");
    p->gate_threshold_db = (float)obs_data_get_double(s, "gate_threshold_db");

    p->deesser_enabled = obs_data_get_bool(s, "deesser_enabled");
    p->deesser_amount = (float)obs_data_get_double(s, "deesser_amount");

    p->agc_enabled = obs_data_get_bool(s, "agc_enabled");
    p->agc_target_db = (float)obs_data_get_double(s, "agc_target_db");
    p->agc_max_boost_db = (float)obs_data_get_double(s, "agc_max_boost_db");
    p->agc_max_cut_db = (float)obs_data_get_double(s, "agc_max_cut_db");
    p->agc_gate_db = (float)obs_data_get_double(s, "agc_gate_db");
    p->agc_speed = (int)obs_data_get_int(s, "agc_speed");

    p->limiter_enabled = obs_data_get_bool(s, "limiter_enabled");
    p->limiter_ceiling_db = (float)obs_data_get_double(s, "limiter_ceiling_db");
    p->limiter_release_ms = (float)obs_data_get_double(s, "limiter_release_ms");
}

static void write_params_into_settings(obs_data_t *s, const cvp_params_t *p)
{
    if (!s || !p)
        return;
    obs_data_set_bool(s, "bypass", p->bypass);
    obs_data_set_int(s, "input_mode", p->input_mode);
    obs_data_set_double(s, "input_gain_db", p->input_gain_db);
    obs_data_set_double(s, "hpf_hz", p->hpf_hz);
    obs_data_set_double(s, "eq_warmth_db", p->eq_warmth_db);
    obs_data_set_double(s, "eq_mud_db", p->eq_mud_db);
    obs_data_set_double(s, "eq_presence_db", p->eq_presence_db);

    obs_data_set_bool(s, "denoise_enabled", p->denoise_enabled);
    obs_data_set_int(s, "ai_engine", p->ai_engine);
    obs_data_set_double(s, "denoise_mix", p->denoise_mix);
    obs_data_set_bool(s, "gate_enabled", p->gate_enabled);
    obs_data_set_double(s, "gate_threshold_db", p->gate_threshold_db);

    obs_data_set_bool(s, "deesser_enabled", p->deesser_enabled);
    obs_data_set_double(s, "deesser_amount", p->deesser_amount);

    obs_data_set_bool(s, "agc_enabled", p->agc_enabled);
    obs_data_set_double(s, "agc_target_db", p->agc_target_db);
    obs_data_set_double(s, "agc_max_boost_db", p->agc_max_boost_db);
    obs_data_set_double(s, "agc_max_cut_db", p->agc_max_cut_db);
    obs_data_set_double(s, "agc_gate_db", p->agc_gate_db);
    obs_data_set_int(s, "agc_speed", p->agc_speed);

    obs_data_set_bool(s, "limiter_enabled", p->limiter_enabled);
    obs_data_set_double(s, "limiter_ceiling_db", p->limiter_ceiling_db);
    obs_data_set_double(s, "limiter_release_ms", p->limiter_release_ms);
}

static const char *cvp_get_name(void *unused)
{
    (void)unused;
    return "KinFx Voice Pro (Apple AI 降噪 · EQ · 自動音量 · Limiter)";
}

static void cvp_get_defaults(obs_data_t *s)
{
    cvp_params_t def;
    cvp_params_default(&def);
    obs_data_set_default_bool(s, "bypass", def.bypass);
    obs_data_set_default_int(s, "input_mode", def.input_mode);
    obs_data_set_default_double(s, "input_gain_db", def.input_gain_db);
    obs_data_set_default_double(s, "hpf_hz", def.hpf_hz);
    obs_data_set_default_double(s, "eq_warmth_db", def.eq_warmth_db);
    obs_data_set_default_double(s, "eq_mud_db", def.eq_mud_db);
    obs_data_set_default_double(s, "eq_presence_db", def.eq_presence_db);

    obs_data_set_default_bool(s, "denoise_enabled", def.denoise_enabled);
    obs_data_set_default_int(s, "ai_engine", def.ai_engine);
    obs_data_set_default_double(s, "denoise_mix", def.denoise_mix);
    obs_data_set_default_bool(s, "gate_enabled", def.gate_enabled);
    obs_data_set_default_double(s, "gate_threshold_db", def.gate_threshold_db);

    obs_data_set_default_bool(s, "deesser_enabled", def.deesser_enabled);
    obs_data_set_default_double(s, "deesser_amount", def.deesser_amount);

    obs_data_set_default_bool(s, "agc_enabled", def.agc_enabled);
    obs_data_set_default_double(s, "agc_target_db", def.agc_target_db);
    obs_data_set_default_double(s, "agc_max_boost_db", def.agc_max_boost_db);
    obs_data_set_default_double(s, "agc_max_cut_db", def.agc_max_cut_db);
    obs_data_set_default_double(s, "agc_gate_db", def.agc_gate_db);
    obs_data_set_default_int(s, "agc_speed", def.agc_speed);

    obs_data_set_default_bool(s, "limiter_enabled", def.limiter_enabled);
    obs_data_set_default_double(s, "limiter_ceiling_db", def.limiter_ceiling_db);
    obs_data_set_default_double(s, "limiter_release_ms", def.limiter_release_ms);
}

static void cvp_update(void *data, obs_data_t *s)
{
    cvp_instance_t *inst = (cvp_instance_t *)data;
    if (!inst)
        return;

    cvp_params_t p;
    read_settings_into_params(s, &p);

    const char *fname = obs_source_get_name(inst->context);
    pthread_mutex_lock(&inst->dsp_lock);
    if (fname && *fname) {
        snprintf(inst->filter_name, sizeof(inst->filter_name), "%s", fname);
    }
    cvp_dsp_set_params(inst->dsp, &p);
    pthread_mutex_unlock(&inst->dsp_lock);

    cvp_panel_refresh(inst->id);
}

static void *cvp_create(obs_data_t *settings, obs_source_t *source)
{
    cvp_instance_t *inst = (cvp_instance_t *)calloc(1, sizeof(cvp_instance_t));
    if (!inst)
        return NULL;

    pthread_mutex_init(&inst->dsp_lock, NULL);
    inst->context = source;
    inst->id = __sync_fetch_and_add(&g_next_id, 1);

    cvp_audio_format_t fmt = current_audio_format();
    atomic_init(&inst->format, fmt);
    inst->dsp = cvp_dsp_create(fmt.sample_rate, fmt.channels);

    const char *fname = obs_source_get_name(source);
    snprintf(inst->filter_name, sizeof(inst->filter_name), "%s", fname ? fname : "KinFx Voice Pro");
    snprintf(inst->parent_name, sizeof(inst->parent_name), "Audio Source");

    register_instance(inst);
    cvp_update(inst, settings);
    return inst;
}

static void cvp_destroy(void *data)
{
    cvp_instance_t *inst = (cvp_instance_t *)data;
    if (!inst)
        return;

    unregister_instance(inst);
    pthread_mutex_lock(&inst->dsp_lock);
    if (inst->dsp) {
        cvp_dsp_destroy(inst->dsp);
        inst->dsp = NULL;
    }
    pthread_mutex_unlock(&inst->dsp_lock);
    pthread_mutex_destroy(&inst->dsp_lock);
    free(inst);
    cvp_panel_refresh(0);
}

static void cvp_filter_add(void *data, obs_source_t *parent)
{
    cvp_instance_t *inst = (cvp_instance_t *)data;
    if (!inst || !parent)
        return;
    const char *pname = obs_source_get_name(parent);
    if (pname && *pname) {
        pthread_mutex_lock(&inst->dsp_lock);
        snprintf(inst->parent_name, sizeof(inst->parent_name), "%s", pname);
        pthread_mutex_unlock(&inst->dsp_lock);
        cvp_panel_refresh(inst->id);
    }
}

static struct obs_audio_data *cvp_filter_audio(void *data, struct obs_audio_data *audio)
{
    cvp_instance_t *inst = (cvp_instance_t *)data;
    if (!inst || !audio || audio->frames == 0)
        return audio;

    cvp_audio_format_t fmt = current_audio_format();

    obs_source_t *parent = obs_filter_get_parent(inst->context);
    const char *pname = parent ? obs_source_get_name(parent) : NULL;

    pthread_mutex_lock(&inst->dsp_lock);
    if (pname && *pname && strcmp(inst->parent_name, pname) != 0) {
        snprintf(inst->parent_name, sizeof(inst->parent_name), "%s", pname);
    }
    cvp_audio_format_t prev = atomic_load_explicit(&inst->format, memory_order_relaxed);
    if (fmt.sample_rate != prev.sample_rate || fmt.channels != prev.channels) {
        cvp_dsp_configure(inst->dsp, fmt.sample_rate, fmt.channels);
        atomic_store_explicit(&inst->format, fmt, memory_order_relaxed);
    }
    float *planes[CVP_MAX_CHANNELS];
    uint32_t active_ch = fmt.channels > CVP_MAX_CHANNELS ? CVP_MAX_CHANNELS : fmt.channels;
    for (uint32_t i = 0; i < active_ch; i++) {
        planes[i] = (float *)audio->data[i];
    }
    /* OBS keeps feeding filters while the source is muted. */
    bool muted = parent && (obs_source_muted(parent) || obs_source_get_volume(parent) <= 0.0f);
    cvp_dsp_set_voice_bus_muted(inst->dsp, muted);
    cvp_dsp_process(inst->dsp, planes, audio->frames);
    pthread_mutex_unlock(&inst->dsp_lock);

    return audio;
}

static bool on_open_panel_btn(obs_properties_t *props, obs_property_t *prop, void *data)
{
    (void)props;
    (void)prop;
    cvp_instance_t *inst = (cvp_instance_t *)data;
    cvp_panel_show(inst ? inst->id : 0);
    return false;
}

static bool on_preset_btn(obs_properties_t *props, obs_property_t *prop, void *data)
{
    (void)props;
    cvp_instance_t *inst = (cvp_instance_t *)data;
    if (!inst)
        return false;
    const char *pname = obs_property_name(prop);
    int pid = 0;
    if (pname && strcmp(pname, "preset_night") == 0) pid = 1;
    else if (pname && strcmp(pname, "preset_live") == 0) pid = 2;
    else if (pname && strcmp(pname, "preset_podcast") == 0) pid = 3;
    cvp_bridge_apply_preset(inst->id, pid);
    return true;
}

static obs_properties_t *cvp_get_properties(void *data)
{
    (void)data;
    obs_properties_t *props = obs_properties_create();
    obs_properties_add_button2(props, "open_panel", "Open Studio Control Panel / 開啟獨立控制面板", on_open_panel_btn, data);
    obs_properties_add_button2(props, "preset_yt", "Preset: YouTube Vocal (Audient iD14) / YouTube 講解", on_preset_btn, data);
    obs_properties_add_button2(props, "preset_night", "Preset: Quiet Late-Night (+20dB) / 深夜細聲", on_preset_btn, data);
    obs_properties_add_button2(props, "preset_live", "Preset: Live Anti-Peak / 激情直播防爆", on_preset_btn, data);
    obs_properties_add_button2(props, "preset_podcast", "Preset: Warm Studio Podcast / 暖厚人聲", on_preset_btn, data);

    obs_properties_add_bool(props, "bypass", "Bypass / 總開關旁路");

    obs_property_t *im = obs_properties_add_list(props, "input_mode", "Channel Routing / 聲道路由", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
    obs_property_list_add_int(im, "Stereo (Original) / 立體聲原樣", CVP_INPUT_STEREO);
    obs_property_list_add_int(im, "Ch 1 -> Dual Mono (iD14 Fix) / 左聲道修復", CVP_INPUT_CH1_DUAL);
    obs_property_list_add_int(im, "Ch 2 -> Dual Mono / Ch2 雙聲道", CVP_INPUT_CH2_DUAL);
    obs_property_list_add_int(im, "L+R Mono Sum / 合併單聲道", CVP_INPUT_MONO_SUM);
    obs_properties_add_float_slider(props, "input_gain_db", "Pre-Gain Trim / 輸入增益 (dB)", -12.0, 18.0, 0.5);

    obs_properties_add_float_slider(props, "hpf_hz", "High-Pass Filter / 高通濾波 (Hz)", 0.0, 150.0, 5.0);
    obs_properties_add_float_slider(props, "eq_warmth_db", "EQ Warmth 180Hz / 低頻厚度 (dB)", -6.0, 9.0, 0.5);
    obs_properties_add_float_slider(props, "eq_mud_db", "EQ Mud Cut 350Hz / 去鼻音濁感 (dB)", -9.0, 6.0, 0.5);
    obs_properties_add_float_slider(props, "eq_presence_db", "EQ Presence 3.5kHz / 清晰度 (dB)", -6.0, 9.0, 0.5);

    obs_properties_add_bool(props, "denoise_enabled", "AI Voice Denoise / AI 語音降噪");
    obs_property_t *eng = obs_properties_add_list(props, "ai_engine", "AI Engine / 降噪引擎", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
    obs_property_list_add_int(eng, "RNNoise (Low-Latency CPU)", CVP_AI_RNNOISE);
    obs_property_list_add_int(eng, "Apple Neural Engine (AUSoundIsolation)", CVP_AI_APPLE_ANE);
    obs_property_list_add_int(eng, "Hybrid Dual-Engine / 雙引擎串聯", CVP_AI_HYBRID);
    obs_properties_add_float_slider(props, "denoise_mix", "Denoise Mix / 降噪強度 (0-1)", 0.0, 1.0, 0.05);
    obs_properties_add_bool(props, "gate_enabled", "Voice Noise Gate / 語音降噪門");
    obs_properties_add_float_slider(props, "gate_threshold_db", "Gate Threshold / 門檻 (dBFS)", -70.0, -25.0, 1.0);

    obs_properties_add_bool(props, "deesser_enabled", "Dynamic De-Esser / 動態去齒音");
    obs_properties_add_float_slider(props, "deesser_amount", "De-Esser Amount / 強度 (0-1)", 0.0, 1.0, 0.05);

    obs_properties_add_bool(props, "agc_enabled", "BS.1770 Auto Gain / 智能自動音量");
    obs_properties_add_float_slider(props, "agc_target_db", "Target Loudness / 目標響度 (LUFS)", -24.0, -10.0, 0.5);
    obs_properties_add_float_slider(props, "agc_max_boost_db", "Max Auto Boost / 最大加聲 (dB)", 0.0, 24.0, 0.5);
    obs_properties_add_float_slider(props, "agc_max_cut_db", "Max Auto Cut / 最大減聲 (dB)", 0.0, 18.0, 0.5);
    obs_properties_add_float_slider(props, "agc_gate_db", "Silence Freeze Gate / 靜音門檻 (dBFS)", -65.0, -30.0, 1.0);

    obs_property_t *spd = obs_properties_add_list(props, "agc_speed", "AGC Response / 追聲速度", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
    obs_property_list_add_int(spd, "Slow / 平順慢調", CVP_AGC_SLOW);
    obs_property_list_add_int(spd, "Broadcast / 廣播標準", CVP_AGC_BROADCAST);
    obs_property_list_add_int(spd, "Fast / 快速追聲", CVP_AGC_FAST);

    obs_properties_add_bool(props, "limiter_enabled", "Lookahead Limiter / 前瞻防爆限制器");
    obs_properties_add_float_slider(props, "limiter_ceiling_db", "Ceiling / 峰值天花板 (dBTP)", -6.0, -0.1, 0.1);
    obs_properties_add_float_slider(props, "limiter_release_ms", "Release / 釋放時間 (ms)", 20.0, 300.0, 5.0);
    return props;
}

static struct obs_source_info cvp_filter_info = {
    .id = CVP_FILTER_ID,
    .type = OBS_SOURCE_TYPE_FILTER,
    .output_flags = OBS_SOURCE_AUDIO,
    .get_name = cvp_get_name,
    .create = cvp_create,
    .destroy = cvp_destroy,
    .get_defaults = cvp_get_defaults,
    .get_properties = cvp_get_properties,
    .update = cvp_update,
    .filter_add = cvp_filter_add,
    .filter_audio = cvp_filter_audio,
};

static struct obs_source_info cvp_legacy_filter_info = {
    .id = CVP_LEGACY_FILTER_ID,
    .type = OBS_SOURCE_TYPE_FILTER,
    .output_flags = OBS_SOURCE_AUDIO | OBS_SOURCE_DEPRECATED,
    .get_name = cvp_get_name,
    .create = cvp_create,
    .destroy = cvp_destroy,
    .get_defaults = cvp_get_defaults,
    .get_properties = cvp_get_properties,
    .update = cvp_update,
    .filter_add = cvp_filter_add,
    .filter_audio = cvp_filter_audio,
};

/* -------------------------------------------------------------------------- */
/* Companion Filter: KinFx BGM Auto-Ducking                                   */
/* -------------------------------------------------------------------------- */

typedef struct cvp_duck_instance {
    cvp_duck_dsp_t *dsp;
    pthread_mutex_t lock;
} cvp_duck_instance_t;

static const char *duck_get_name(void *unused)
{
    (void)unused;
    return "KinFx BGM Auto-Ducking";
}

static void duck_get_defaults(obs_data_t *s)
{
    cvp_duck_params_t def;
    cvp_duck_params_default(&def);
    obs_data_set_default_bool(s, "enabled", def.enabled);
    obs_data_set_default_double(s, "depth_db", def.depth_db);
    obs_data_set_default_double(s, "attack_ms", def.attack_ms);
    obs_data_set_default_double(s, "release_ms", def.release_ms);
}

static void duck_update(void *data, obs_data_t *s)
{
    cvp_duck_instance_t *d = (cvp_duck_instance_t *)data;
    if (!d) return;
    cvp_duck_params_t p;
    cvp_duck_params_default(&p);
    p.enabled = obs_data_get_bool(s, "enabled");
    p.depth_db = (float)obs_data_get_double(s, "depth_db");
    p.attack_ms = (float)obs_data_get_double(s, "attack_ms");
    p.release_ms = (float)obs_data_get_double(s, "release_ms");
    pthread_mutex_lock(&d->lock);
    cvp_duck_set_params(d->dsp, &p);
    pthread_mutex_unlock(&d->lock);
}

static void *duck_create(obs_data_t *s, obs_source_t *source)
{
    (void)source;
    cvp_duck_instance_t *d = (cvp_duck_instance_t *)calloc(1, sizeof(cvp_duck_instance_t));
    if (!d) return NULL;
    pthread_mutex_init(&d->lock, NULL);
    d->dsp = cvp_duck_create(current_audio_format().sample_rate);
    duck_update(d, s);
    return d;
}

static void duck_destroy(void *data)
{
    cvp_duck_instance_t *d = (cvp_duck_instance_t *)data;
    if (!d) return;
    pthread_mutex_lock(&d->lock);
    cvp_duck_destroy(d->dsp);
    d->dsp = NULL;
    pthread_mutex_unlock(&d->lock);
    pthread_mutex_destroy(&d->lock);
    free(d);
}

static struct obs_audio_data *duck_filter_audio(void *data, struct obs_audio_data *audio)
{
    cvp_duck_instance_t *d = (cvp_duck_instance_t *)data;
    if (!d || !audio || audio->frames == 0)
        return audio;
    cvp_audio_format_t fmt = current_audio_format();
    uint32_t ch = fmt.channels;
    if (ch > CVP_MAX_CHANNELS) ch = CVP_MAX_CHANNELS;

    float *planes[CVP_MAX_CHANNELS];
    for (uint32_t i = 0; i < ch; i++) planes[i] = (float *)audio->data[i];

    pthread_mutex_lock(&d->lock);
    cvp_duck_configure(d->dsp, fmt.sample_rate);
    cvp_duck_process(d->dsp, planes, ch, audio->frames);
    pthread_mutex_unlock(&d->lock);
    return audio;
}

static obs_properties_t *duck_get_properties(void *data)
{
    (void)data;
    obs_properties_t *props = obs_properties_create();
    obs_properties_add_bool(props, "enabled", "Enable Voice Ducking / 啟用人聲閃避音樂");
    obs_properties_add_float_slider(props, "depth_db", "Duck Depth / 閃避深度 (dB)", -20.0, -1.0, 0.5);
    obs_properties_add_float_slider(props, "attack_ms", "Attack / 壓低速度 (ms)", 10.0, 200.0, 5.0);
    obs_properties_add_float_slider(props, "release_ms", "Release / 回升速度 (ms)", 100.0, 1500.0, 25.0);
    return props;
}

static struct obs_source_info cvp_duck_filter_info = {
    .id = CVP_DUCK_FILTER_ID,
    .type = OBS_SOURCE_TYPE_FILTER,
    .output_flags = OBS_SOURCE_AUDIO,
    .get_name = duck_get_name,
    .create = duck_create,
    .destroy = duck_destroy,
    .get_defaults = duck_get_defaults,
    .get_properties = duck_get_properties,
    .update = duck_update,
    .filter_audio = duck_filter_audio,
};

/* -------------------------------------------------------------------------- */
/* Bridge API                                                                 */
/* -------------------------------------------------------------------------- */

size_t cvp_bridge_list_instances(cvp_instance_info_t *out, size_t max_count)
{
    if (!out || max_count == 0)
        return 0;
    size_t count = 0;
    pthread_mutex_lock(&g_reg_lock);
    for (int i = 0; i < CVP_MAX_INSTANCES && count < max_count; i++) {
        cvp_instance_t *inst = g_instances[i];
        if (!inst) continue;
        cvp_params_t p;
        pthread_mutex_lock(&inst->dsp_lock);
        cvp_dsp_get_params(inst->dsp, &p);
        out[count].id = inst->id;
        snprintf(out[count].parent_name, sizeof(out[count].parent_name), "%s", inst->parent_name);
        snprintf(out[count].filter_name, sizeof(out[count].filter_name), "%s", inst->filter_name);
        snprintf(out[count].label, sizeof(out[count].label), "%s  (%s)", inst->parent_name, inst->filter_name);
        out[count].bypass = p.bypass;
        pthread_mutex_unlock(&inst->dsp_lock);
        count++;
    }
    pthread_mutex_unlock(&g_reg_lock);
    return count;
}

bool cvp_bridge_get_params(uint64_t inst_id, cvp_params_t *out_params)
{
    if (!out_params) return false;
    pthread_mutex_lock(&g_reg_lock);
    cvp_instance_t *inst = find_instance_locked(inst_id);
    if (!inst) {
        pthread_mutex_unlock(&g_reg_lock);
        return false;
    }
    pthread_mutex_lock(&inst->dsp_lock);
    cvp_dsp_get_params(inst->dsp, out_params);
    pthread_mutex_unlock(&inst->dsp_lock);
    pthread_mutex_unlock(&g_reg_lock);
    return true;
}

bool cvp_bridge_apply_params(uint64_t inst_id, const cvp_params_t *params)
{
    if (!params) return false;
    pthread_mutex_lock(&g_reg_lock);
    cvp_instance_t *inst = find_instance_locked(inst_id);
    if (!inst) {
        pthread_mutex_unlock(&g_reg_lock);
        return false;
    }
    obs_source_t *src = obs_source_get_ref(inst->context);
    pthread_mutex_lock(&inst->dsp_lock);
    cvp_dsp_set_params(inst->dsp, params);
    pthread_mutex_unlock(&inst->dsp_lock);
    pthread_mutex_unlock(&g_reg_lock);

    if (src) {
        obs_data_t *s = obs_source_get_settings(src);
        if (s) {
            write_params_into_settings(s, params);
            obs_source_update(src, s);
            obs_source_update_properties(src);
            obs_data_release(s);
        }
        obs_source_release(src);
    }
    return true;
}

bool cvp_bridge_apply_preset(uint64_t inst_id, int preset_id)
{
    cvp_params_t cur, p;
    if (!cvp_bridge_get_params(inst_id, &cur)) return false;
    cvp_params_preset(&p, preset_id);
    if (p.bypass) {
        /* Bypass is a comparison switch; keep the tuning underneath. */
        p = cur;
        p.bypass = true;
    } else {
        /* Routing and trim belong to the interface, not to the scene. */
        p.input_mode = cur.input_mode;
        p.input_gain_db = cur.input_gain_db;
    }
    return cvp_bridge_apply_params(inst_id, &p);
}

bool cvp_bridge_get_telemetry(uint64_t inst_id, cvp_telemetry_snapshot_t *out_snap)
{
    if (!out_snap) return false;
    memset(out_snap, 0, sizeof(*out_snap));
    pthread_mutex_lock(&g_reg_lock);
    cvp_instance_t *inst = find_instance_locked(inst_id);
    if (!inst || !inst->dsp) {
        pthread_mutex_unlock(&g_reg_lock);
        return false;
    }
    const cvp_telemetry_t *t = cvp_dsp_telemetry(inst->dsp);
    out_snap->input_peak_db = atomic_load_explicit(&t->input_peak_db, memory_order_relaxed);
    out_snap->output_peak_db = atomic_load_explicit(&t->output_peak_db, memory_order_relaxed);
    out_snap->output_lufs_db = atomic_load_explicit(&t->output_lufs_db, memory_order_relaxed);
    out_snap->denoise_vad = atomic_load_explicit(&t->denoise_vad, memory_order_relaxed);
    out_snap->deesser_gr_db = atomic_load_explicit(&t->deesser_gr_db, memory_order_relaxed);
    out_snap->agc_gain_db = atomic_load_explicit(&t->agc_gain_db, memory_order_relaxed);
    out_snap->limiter_gr_db = atomic_load_explicit(&t->limiter_gr_db, memory_order_relaxed);
    out_snap->processed_frames = atomic_load_explicit(&t->processed_frames, memory_order_relaxed);
    out_snap->apple_ai_ready = atomic_load_explicit(&t->apple_ai_ready, memory_order_relaxed);
    out_snap->voice_ducking_active = cvp_shared_voice_is_speaking();
    cvp_audio_format_t fmt = atomic_load_explicit(&inst->format, memory_order_relaxed);
    out_snap->sample_rate = fmt.sample_rate;
    out_snap->channels = fmt.channels;

    uint32_t widx = atomic_load_explicit(&t->scope_write_idx, memory_order_acquire);
    for (int i = 0; i < CVP_SCOPE_POINTS; i++) {
        uint32_t slot = (widx + (uint32_t)i) % CVP_SCOPE_POINTS;
        out_snap->scope_in_db[i] = atomic_load_explicit(&t->scope_in_db[slot], memory_order_relaxed);
        out_snap->scope_out_db[i] = atomic_load_explicit(&t->scope_out_db[slot], memory_order_relaxed);
    }

    out_snap->valid = true;
    pthread_mutex_unlock(&g_reg_lock);
    return true;
}

typedef struct enum_audio_ctx {
    cvp_audio_source_info_t *out;
    size_t max_count;
    size_t count;
} enum_audio_ctx_t;

static void check_filters_cb(obs_source_t *parent, obs_source_t *filter, void *param)
{
    (void)parent;
    cvp_audio_source_info_t *info = (cvp_audio_source_info_t *)param;
    const char *fid = obs_source_get_id(filter);
    if (!fid) return;
    if (strcmp(fid, CVP_FILTER_ID) == 0 || strcmp(fid, CVP_LEGACY_FILTER_ID) == 0) {
        info->has_filter = true;
    } else if (strcmp(fid, CVP_DUCK_FILTER_ID) == 0) {
        info->has_duck_filter = true;
    }
}

static bool enum_audio_cb(void *param, obs_source_t *src)
{
    enum_audio_ctx_t *ctx = (enum_audio_ctx_t *)param;
    if (ctx->count >= ctx->max_count) return false;
    uint32_t flags = obs_source_get_output_flags(src);
    if ((flags & OBS_SOURCE_AUDIO) == 0) return true;
    if (obs_source_get_type(src) == OBS_SOURCE_TYPE_FILTER) return true;

    const char *name = obs_source_get_name(src);
    const char *sid = obs_source_get_id(src);
    if (!name || !*name) return true;

    cvp_audio_source_info_t item;
    memset(&item, 0, sizeof(item));
    snprintf(item.name, sizeof(item.name), "%s", name);
    snprintf(item.source_id, sizeof(item.source_id), "%s", sid ? sid : "");
    obs_source_enum_filters(src, check_filters_cb, &item);
    ctx->out[ctx->count++] = item;
    return true;
}

size_t cvp_bridge_list_audio_sources(cvp_audio_source_info_t *out, size_t max_count)
{
    if (!out || max_count == 0) return 0;
    enum_audio_ctx_t ctx = {.out = out, .max_count = max_count, .count = 0};
    obs_enum_sources(enum_audio_cb, &ctx);
    return ctx.count;
}

uint64_t cvp_bridge_attach_to_source(const char *source_name)
{
    if (!source_name || !*source_name) return 0;
    obs_source_t *target = obs_get_source_by_name(source_name);
    if (!target) return 0;

    obs_data_t *s = obs_data_create();
    cvp_params_t def;
    cvp_params_default(&def);
    write_params_into_settings(s, &def);

    obs_source_t *flt = obs_source_create(CVP_FILTER_ID, "KinFx Voice Pro", s, NULL);
    obs_data_release(s);
    if (!flt) {
        obs_source_release(target);
        return 0;
    }

    obs_source_filter_add(target, flt);
    /* Registry slots are reused, so look up the instance just created. */
    const cvp_instance_t *inst = (const cvp_instance_t *)obs_obj_get_data(flt);
    uint64_t id = inst ? inst->id : 0;
    obs_source_release(flt);
    obs_source_release(target);
    return id;
}

bool cvp_bridge_attach_duck_to_source(const char *source_name, float depth_db)
{
    if (!source_name || !*source_name) return false;
    obs_source_t *target = obs_get_source_by_name(source_name);
    if (!target) return false;

    obs_data_t *s = obs_data_create();
    cvp_duck_params_t def;
    cvp_duck_params_default(&def);
    def.depth_db = depth_db;
    obs_data_set_bool(s, "enabled", def.enabled);
    obs_data_set_double(s, "depth_db", def.depth_db);
    obs_data_set_double(s, "attack_ms", def.attack_ms);
    obs_data_set_double(s, "release_ms", def.release_ms);

    obs_source_t *flt = obs_source_create(CVP_DUCK_FILTER_ID, "KinFx BGM Auto-Ducking", s, NULL);
    obs_data_release(s);
    if (!flt) {
        obs_source_release(target);
        return false;
    }
    obs_source_filter_add(target, flt);
    obs_source_release(flt);
    obs_source_release(target);
    return true;
}

static void on_tools_menu_clicked(void *unused)
{
    (void)unused;
    cvp_panel_show(0);
}

bool obs_module_load(void)
{
    obs_register_source(&cvp_filter_info);
    obs_register_source(&cvp_legacy_filter_info);
    obs_register_source(&cvp_duck_filter_info);
    obs_frontend_add_tools_menu_item("KinFx Voice Pro — Studio Panel (控制面板)", on_tools_menu_clicked, NULL);
    blog(LOG_INFO, "[KinFx Voice Pro] Loaded v2.0.0 (Apple Neural Engine + RNNoise + BS.1770 AGC + De-Esser + 3-Band EQ + Lookahead Limiter + BGM Ducking)");
    return true;
}

void obs_module_unload(void)
{
    cvp_panel_shutdown();
    blog(LOG_INFO, "[KinFx Voice Pro] Unloaded");
}
