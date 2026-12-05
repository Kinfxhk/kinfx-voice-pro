#import <Cocoa/Cocoa.h>
#import "../src/panel_ui.mm"
#include <math.h>
#include <string.h>
#include <unistd.h>

static cvp_params_t g_mock_params;

extern "C" size_t cvp_bridge_list_instances(cvp_instance_info_t *out, size_t max_count)
{
    if (!out || max_count == 0) return 0;
    memset(out, 0, sizeof(*out));
    out[0].id = 1;
    snprintf(out[0].parent_name, sizeof(out[0].parent_name), "Audient iD14 Mic");
    snprintf(out[0].filter_name, sizeof(out[0].filter_name), "KinFx Voice Pro");
    snprintf(out[0].label, sizeof(out[0].label), "Audient iD14 Mic  (KinFx Voice Pro)");
    out[0].bypass = g_mock_params.bypass;
    return 1;
}

extern "C" bool cvp_bridge_get_params(uint64_t inst_id, cvp_params_t *out_params)
{
    (void)inst_id;
    *out_params = g_mock_params;
    return true;
}

extern "C" bool cvp_bridge_apply_params(uint64_t inst_id, const cvp_params_t *params)
{
    (void)inst_id;
    g_mock_params = *params;
    return true;
}

extern "C" bool cvp_bridge_apply_preset(uint64_t inst_id, int preset_id)
{
    (void)inst_id;
    cvp_params_preset(&g_mock_params, preset_id);
    return true;
}

extern "C" bool cvp_bridge_get_telemetry(uint64_t inst_id, cvp_telemetry_snapshot_t *out_snap)
{
    (void)inst_id;
    memset(out_snap, 0, sizeof(*out_snap));
    out_snap->input_peak_db = -24.2f;
    out_snap->output_peak_db = -1.2f;
    out_snap->output_lufs_db = -16.0f;
    out_snap->denoise_vad = 0.89f;
    out_snap->deesser_gr_db = -2.4f;
    out_snap->agc_gain_db = 8.1f;
    out_snap->limiter_gr_db = -1.8f;
    out_snap->sample_rate = 48000;
    out_snap->channels = 2;
    out_snap->apple_ai_ready = true;
    out_snap->valid = true;
    return true;
}

extern "C" size_t cvp_bridge_list_audio_sources(cvp_audio_source_info_t *out, size_t max_count)
{
    if (!out || max_count == 0) return 0;
    memset(out, 0, sizeof(cvp_audio_source_info_t) * 2);
    snprintf(out[0].name, sizeof(out[0].name), "Audient iD14 Mic");
    out[0].has_filter = true;
    snprintf(out[1].name, sizeof(out[1].name), "Desktop Audio (BGM)");
    out[1].has_duck_filter = true;
    return 2;
}

extern "C" uint64_t cvp_bridge_attach_to_source(const char *source_name)
{
    (void)source_name;
    return 1;
}

extern "C" bool cvp_bridge_attach_duck_to_source(const char *source_name, float depth_db)
{
    (void)source_name;
    (void)depth_db;
    return true;
}

static void pumpRunLoop(NSTimeInterval sec)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:sec]];
}

static void renderWindowToPNG(NSWindow *win, NSString *path)
{
    [win makeKeyAndOrderFront:nil];
    [win.contentView layoutSubtreeIfNeeded];
    [win displayIfNeeded];
    pumpRunLoop(0.25);

    NSInteger wid = win.windowNumber;
    if (wid > 0) {
        NSTask *t = [[NSTask alloc] init];
        t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
        t.arguments = @[@"-x", @"-o", @"-l", [NSString stringWithFormat:@"%ld", (long)wid], path];
        [t launchAndReturnError:nil];
        [t waitUntilExit];
        if (t.terminationStatus == 0 && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
            printf("Captured live window (%ld) -> %s\n", (long)wid, [path UTF8String]);
            return;
        }
    }

    NSView *content = win.contentView;
    NSRect bounds = content.bounds;
    NSBitmapImageRep *rep = [content bitmapImageRepForCachingDisplayInRect:bounds];
    [content cacheDisplayInRect:bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:path atomically:YES];
    printf("Fallback rendered %.0fx%.0f -> %s\n", bounds.size.width, bounds.size.height, [path UTF8String]);
}

static void applyMockTelemetry(CVPPanelController *ctrl)
{
    ctrl.meterView.active = YES;
    ctrl.meterView.inputPeakDB = -24.2f;
    ctrl.meterView.outputPeakDB = -1.2f;
    ctrl.meterView.outputLUFSDB = -16.0f;
    ctrl.meterView.denoiseVAD = 0.89f;
    ctrl.meterView.deesserGRDB = -2.4f;
    ctrl.meterView.agcGainDB = 8.1f;
    ctrl.meterView.limiterGRDB = -1.8f;
    ctrl.meterView.sampleRate = 48000;
    ctrl.meterView.channels = 2;
    ctrl.meterView.appleAIReady = YES;

    float sIn[CVP_SCOPE_POINTS], sOut[CVP_SCOPE_POINTS];
    for (int i = 0; i < CVP_SCOPE_POINTS; i++) {
        float t = (float)i * 0.22f;
        float env = (i % 24 < 16) ? 1.0f : 0.15f;
        sIn[i] = -46.0f + env * (18.0f + 7.0f * sinf(t) + 4.0f * cosf(t * 2.1f));
        sOut[i] = -38.0f + env * (20.0f + 4.0f * sinf(t) + 2.0f * cosf(t * 2.1f));
        if (sOut[i] > -1.0f) sOut[i] = -1.0f;
    }
    [ctrl.meterView setScopeIn:sIn out:sOut];
    [ctrl.meterView setNeedsDisplay:YES];
}

int main(int argc, const char *argv[])
{
    (void)argc;
    (void)argv;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp activateIgnoringOtherApps:YES];
        cvp_params_preset(&g_mock_params, 0);

        CVPPanelController *ctrl = [[CVPPanelController alloc] init];
        [ctrl reloadInstancesSelecting:1];

        NSString *outDir = [[NSProcessInfo processInfo].environment objectForKey:@"CVP_CAP_DIR"] ?: @"/tmp";
        [[NSFileManager defaultManager] createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];

        /* 1. Pro Rack (English - YouTube Vocal + Apple ANE) */
        cvp_params_preset(&g_mock_params, 0);
        g_mock_params.ai_engine = CVP_AI_APPLE_ANE;
        [ctrl setEnglishLanguage:YES];
        [ctrl applyUIMode:YES];
        [ctrl syncControlsFromEngine];
        applyMockTelemetry(ctrl);
        renderWindowToPNG(ctrl.window, [outDir stringByAppendingPathComponent:@"pro-rack-en.png"]);

        /* 2. Quick Mode (English) */
        [ctrl applyUIMode:NO];
        applyMockTelemetry(ctrl);
        renderWindowToPNG(ctrl.window, [outDir stringByAppendingPathComponent:@"quick-mode-en.png"]);

        /* 3. Pro Rack (Traditional Chinese - Late Night +20dB Dual AI) */
        cvp_params_preset(&g_mock_params, 1);
        [ctrl setEnglishLanguage:NO];
        [ctrl applyUIMode:YES];
        [ctrl syncControlsFromEngine];
        applyMockTelemetry(ctrl);
        renderWindowToPNG(ctrl.window, [outDir stringByAppendingPathComponent:@"pro-rack-zh.png"]);

        /* 4. Quick Mode (Traditional Chinese) */
        cvp_params_preset(&g_mock_params, 0);
        [ctrl applyUIMode:NO];
        [ctrl syncControlsFromEngine];
        applyMockTelemetry(ctrl);
        renderWindowToPNG(ctrl.window, [outDir stringByAppendingPathComponent:@"quick-mode-zh.png"]);
    }
    return 0;
}
