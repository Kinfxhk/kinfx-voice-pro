#import <Cocoa/Cocoa.h>
#import "plugin_bridge.h"

#include <math.h>
#include <stdio.h>

static inline CGFloat clampCG(CGFloat v, CGFloat lo, CGFloat hi)
{
    return v < lo ? lo : (v > hi ? hi : v);
}

#define LSTR(zh, en) (self.englishMode ? (en) : (zh))

/* -------------------------------------------------------------------------- */
/* Custom 30fps Broadcast Meter + 3s Rolling Waveform Scope View              */
/* -------------------------------------------------------------------------- */

@interface CVPMeterStripView : NSView
@property (nonatomic, assign) float inputPeakDB;
@property (nonatomic, assign) float outputPeakDB;
@property (nonatomic, assign) float outputLUFSDB;
@property (nonatomic, assign) float denoiseVAD;
@property (nonatomic, assign) float deesserGRDB;
@property (nonatomic, assign) float agcGainDB;
@property (nonatomic, assign) float limiterGRDB;
@property (nonatomic, assign) float targetLUFS;
@property (nonatomic, assign) float ceilingDB;
@property (nonatomic, assign) uint32_t sampleRate;
@property (nonatomic, assign) uint32_t channels;
@property (nonatomic, assign) int aiEngine;
@property (nonatomic, assign) BOOL appleAIReady;
@property (nonatomic, assign) BOOL duckingActive;
@property (nonatomic, assign) BOOL englishMode;
@property (nonatomic, assign) BOOL active;
@end

@implementation CVPMeterStripView {
    float _scopeIn[CVP_SCOPE_POINTS];
    float _scopeOut[CVP_SCOPE_POINTS];
}

- (BOOL)isFlipped
{
    return YES;
}

- (NSSize)intrinsicContentSize
{
    return NSMakeSize(NSViewNoIntrinsicMetric, 114.0);
}

- (void)setScopeIn:(const float *)inDB out:(const float *)outDB
{
    if (inDB) memcpy(_scopeIn, inDB, sizeof(_scopeIn));
    if (outDB) memcpy(_scopeOut, outDB, sizeof(_scopeOut));
}

- (void)drawBarTrack:(NSRect)r
                fill:(CGFloat)norm
               color:(NSColor *)color
               title:(NSString *)title
           valueText:(NSString *)valText
{
    [[NSColor colorWithSRGBRed:0.085 green:0.105 blue:0.14 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4] fill];

    CGFloat clamped = clampCG(norm, 0.0, 1.0);
    if (clamped > 0.002) {
        NSRect fillRect = NSMakeRect(r.origin.x, r.origin.y, r.size.width * clamped, r.size.height);
        [color setFill];
        [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:4 yRadius:4] fill];
    }

    NSDictionary *titleAttr = @{
        NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.86 alpha:1.0]
    };
    NSDictionary *valAttr = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.96 alpha:1.0]
    };
    NSSize ts = [title sizeWithAttributes:titleAttr];
    NSSize vs = [valText sizeWithAttributes:valAttr];
    [title drawAtPoint:NSMakePoint(r.origin.x + 8, r.origin.y + (r.size.height - ts.height) * 0.5) withAttributes:titleAttr];
    [valText drawAtPoint:NSMakePoint(NSMaxX(r) - vs.width - 8, r.origin.y + (r.size.height - vs.height) * 0.5) withAttributes:valAttr];
}

- (void)drawBidirectionalBar:(NSRect)r gainDB:(float)gainDB title:(NSString *)title
{
    [[NSColor colorWithSRGBRed:0.085 green:0.105 blue:0.14 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4] fill];

    CGFloat midX = NSMidX(r);
    [[NSColor colorWithWhite:0.38 alpha:0.85] setFill];
    NSRectFill(NSMakeRect(midX - 0.5, r.origin.y + 3, 1.0, r.size.height - 6));

    if (gainDB >= 0.0f) {
        CGFloat frac = clampCG(gainDB / 24.0f, 0.0, 1.0);
        CGFloat w = (r.size.width * 0.5f) * frac;
        if (w > 1.0) {
            [[NSColor colorWithSRGBRed:0.20 green:0.65 blue:0.95 alpha:0.88] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(midX, r.origin.y, w, r.size.height) xRadius:3 yRadius:3] fill];
        }
    } else {
        CGFloat frac = clampCG((-gainDB) / 18.0f, 0.0, 1.0);
        CGFloat w = (r.size.width * 0.5f) * frac;
        if (w > 1.0) {
            [[NSColor colorWithSRGBRed:0.95 green:0.62 blue:0.18 alpha:0.88] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(midX - w, r.origin.y, w, r.size.height) xRadius:3 yRadius:3] fill];
        }
    }

    NSDictionary *titleAttr = @{
        NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.86 alpha:1.0]
    };
    NSDictionary *valAttr = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.96 alpha:1.0]
    };
    NSString *valText = [NSString stringWithFormat:@"%+.1f dB", gainDB];
    NSSize ts = [title sizeWithAttributes:titleAttr];
    NSSize vs = [valText sizeWithAttributes:valAttr];
    [title drawAtPoint:NSMakePoint(r.origin.x + 8, r.origin.y + (r.size.height - ts.height) * 0.5) withAttributes:titleAttr];
    [valText drawAtPoint:NSMakePoint(NSMaxX(r) - vs.width - 8, r.origin.y + (r.size.height - vs.height) * 0.5) withAttributes:valAttr];
}

- (void)drawScopeInRect:(NSRect)r
{
    [[NSColor colorWithSRGBRed:0.075 green:0.092 blue:0.125 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5] fill];
    [[NSColor colorWithWhite:1.0 alpha:0.06] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5] stroke];

    CGFloat plotTop = r.origin.y + 18.0;
    CGFloat plotH = MAX(20.0, r.size.height - 24.0);
    CGFloat ceilNorm = clampCG((self.ceilingDB + 60.0f) / 60.0f, 0.0, 1.0);
    CGFloat targNorm = clampCG((self.targetLUFS + 60.0f) / 60.0f, 0.0, 1.0);
    CGFloat ceilY = plotTop + (1.0 - ceilNorm) * plotH;
    CGFloat targY = plotTop + (1.0 - targNorm) * plotH;

    CGFloat dash[2] = {4.0, 3.0};
    NSBezierPath *cp = [NSBezierPath bezierPath];
    [cp setLineDash:dash count:2 phase:0];
    [cp moveToPoint:NSMakePoint(r.origin.x + 4, ceilY)];
    [cp lineToPoint:NSMakePoint(NSMaxX(r) - 4, ceilY)];
    [[NSColor colorWithSRGBRed:0.95 green:0.35 blue:0.30 alpha:0.50] setStroke];
    [cp stroke];

    NSBezierPath *tp = [NSBezierPath bezierPath];
    [tp setLineDash:dash count:2 phase:0];
    [tp moveToPoint:NSMakePoint(r.origin.x + 4, targY)];
    [tp lineToPoint:NSMakePoint(NSMaxX(r) - 4, targY)];
    [[NSColor colorWithSRGBRed:0.25 green:0.80 blue:0.75 alpha:0.45] setStroke];
    [tp stroke];

    NSBezierPath *inPath = [NSBezierPath bezierPath];
    NSBezierPath *outPath = [NSBezierPath bezierPath];
    CGFloat dx = (r.size.width - 8.0) / (CGFloat)(CVP_SCOPE_POINTS - 1);
    for (int i = 0; i < CVP_SCOPE_POINTS; i++) {
        CGFloat x = r.origin.x + 4.0 + dx * (CGFloat)i;
        CGFloat inN = clampCG((_scopeIn[i] + 60.0f) / 60.0f, 0.0, 1.0);
        CGFloat outN = clampCG((_scopeOut[i] + 60.0f) / 60.0f, 0.0, 1.0);
        CGFloat iy = plotTop + (1.0 - inN) * plotH;
        CGFloat oy = plotTop + (1.0 - outN) * plotH;
        if (i == 0) {
            [inPath moveToPoint:NSMakePoint(x, iy)];
            [outPath moveToPoint:NSMakePoint(x, oy)];
        } else {
            [inPath lineToPoint:NSMakePoint(x, iy)];
            [outPath lineToPoint:NSMakePoint(x, oy)];
        }
    }
    [inPath setLineWidth:1.2];
    [[NSColor colorWithWhite:0.55 alpha:0.55] setStroke];
    [inPath stroke];

    [outPath setLineWidth:1.8];
    [[NSColor colorWithSRGBRed:0.22 green:0.86 blue:0.72 alpha:0.95] setStroke];
    [outPath stroke];

    NSDictionary *lblAttr = @{
        NSFontAttributeName: [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.68 alpha:1.0]
    };
    NSString *scopeHdr = self.englishMode
                             ? @"3s WAVEFORM  (Gray=Raw · Teal=Processed)"
                             : @"3s WAVEFORM  (灰=原聲 · 綠=處理後)";
    [scopeHdr drawAtPoint:NSMakePoint(r.origin.x + 7, r.origin.y + 4) withAttributes:lblAttr];
}

- (void)drawRect:(NSRect)dirtyRect
{
    [super drawRect:dirtyRect];

    NSRect bounds = self.bounds;
    [[NSColor colorWithSRGBRed:0.105 green:0.125 blue:0.165 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:8 yRadius:8] fill];
    [[NSColor colorWithWhite:1.0 alpha:0.09] setStroke];
    NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 0.5, 0.5) xRadius:8 yRadius:8];
    [border setLineWidth:1.0];
    [border stroke];

    CGFloat padX = 12.0;
    CGFloat padY = 10.0;
    CGFloat barH = 24.0;
    CGFloat gapY = 10.0;
    CGFloat gapX = 8.0;
    CGFloat innerW = bounds.size.width - padX * 2.0;
    CGFloat metersW = floor(innerW * 0.58);
    CGFloat scopeX = padX + metersW + 12.0;
    CGFloat scopeW = innerW - metersW - 12.0;
    CGFloat colW = (metersW - gapX) * 0.5;

    float inNorm = (self.inputPeakDB + 60.0f) / 60.0f;
    float outNorm = (self.outputPeakDB + 60.0f) / 60.0f;
    float grNorm = (-self.limiterGRDB) / 18.0f;

    NSColor *inColor = (self.inputPeakDB > -3.0f)
                           ? [NSColor colorWithSRGBRed:0.95 green:0.35 blue:0.30 alpha:0.88]
                           : [NSColor colorWithSRGBRed:0.20 green:0.78 blue:0.55 alpha:0.85];
    NSColor *outColor = (self.outputPeakDB > -1.0f)
                            ? [NSColor colorWithSRGBRed:0.95 green:0.35 blue:0.30 alpha:0.90]
                            : [NSColor colorWithSRGBRed:0.18 green:0.75 blue:0.65 alpha:0.88];

    CGFloat r0 = padY;
    CGFloat r1 = padY + barH + gapY;
    CGFloat r2 = padY + (barH + gapY) * 2.0;
    CGFloat col1X = padX + colW + gapX;

    [self drawBarTrack:NSMakeRect(padX, r0, colW, barH)
                  fill:inNorm
                 color:inColor
                 title:@"IN PEAK"
             valueText:[NSString stringWithFormat:@"%.1f dB", self.inputPeakDB]];

    [self drawBarTrack:NSMakeRect(col1X, r0, colW, barH)
                  fill:outNorm
                 color:outColor
                 title:@"OUT PEAK"
             valueText:[NSString stringWithFormat:@"%.1f dBTP", self.outputPeakDB]];

    [self drawBidirectionalBar:NSMakeRect(padX, r1, colW, barH)
                        gainDB:self.agcGainDB
                         title:@"AUTO GAIN"];

    [self drawBarTrack:NSMakeRect(col1X, r1, colW, barH)
                  fill:grNorm
                 color:[NSColor colorWithSRGBRed:0.92 green:0.32 blue:0.28 alpha:0.88]
                 title:@"LIMITER GR"
             valueText:[NSString stringWithFormat:@"%.1f dB", self.limiterGRDB]];

    [self drawBarTrack:NSMakeRect(padX, r2, colW, barH)
                  fill:self.denoiseVAD
                 color:[NSColor colorWithSRGBRed:0.18 green:0.70 blue:0.86 alpha:0.85]
                 title:(self.deesserGRDB < -0.4f ? @"VAD · DE-ESS" : @"AI VOICE VAD")
             valueText:(self.deesserGRDB < -0.4f
                            ? [NSString stringWithFormat:@"%d%% | %.1fdB", (int)roundf(self.denoiseVAD * 100.0f), self.deesserGRDB]
                            : [NSString stringWithFormat:@"%d%%", (int)roundf(self.denoiseVAD * 100.0f)])];

    [[NSColor colorWithSRGBRed:0.085 green:0.105 blue:0.14 alpha:1.0] setFill];
    NSRect statBox = NSMakeRect(col1X, r2, colW, barH);
    [[NSBezierPath bezierPathWithRoundedRect:statBox xRadius:4 yRadius:4] fill];

    NSString *engTag = (self.aiEngine == CVP_AI_APPLE_ANE && self.appleAIReady)
                           ? @"ANE"
                           : ((self.aiEngine == CVP_AI_HYBRID && self.appleAIReady) ? @"HYB" : @"RNN");
    NSString *statusLine = self.active
                               ? [NSString stringWithFormat:@"%.1f LUFS · %@ · %uk", self.outputLUFSDB, engTag, self.sampleRate / 1000]
                               : (self.englishMode ? @"Select or attach a mic source" : @"請先選擇或套用麥克風");
    NSDictionary *statAttr = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: self.active ? [NSColor colorWithSRGBRed:0.55 green:0.92 blue:0.82 alpha:1.0]
                                                    : [NSColor colorWithWhite:0.62 alpha:1.0]
    };
    NSSize ss = [statusLine sizeWithAttributes:statAttr];
    [statusLine drawAtPoint:NSMakePoint(statBox.origin.x + 8, statBox.origin.y + (statBox.size.height - ss.height) * 0.5) withAttributes:statAttr];

    [self drawScopeInRect:NSMakeRect(scopeX, padY, scopeW, bounds.size.height - padY * 2.0)];
}

@end

/* -------------------------------------------------------------------------- */
/* Auto-Layout Card & Slider Helpers                                          */
/* -------------------------------------------------------------------------- */

static NSView *makeRackCardWithStack(NSString *title, NSStackView *__strong *outStack)
{
    NSView *card = [[NSView alloc] initWithFrame:NSZeroRect];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.wantsLayer = YES;
    card.layer.backgroundColor = [NSColor colorWithSRGBRed:0.105 green:0.125 blue:0.165 alpha:1.0].CGColor;
    card.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.08].CGColor;
    card.layer.borderWidth = 1.0;
    card.layer.cornerRadius = 8.0;

    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 7.0;
    stack.edgeInsets = NSEdgeInsetsMake(11.0, 13.0, 11.0, 13.0);
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
    ]];

    NSTextField *hdr = [NSTextField labelWithString:title];
    hdr.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightBold];
    hdr.textColor = [NSColor colorWithSRGBRed:0.88 green:0.92 blue:0.98 alpha:1.0];
    [stack addArrangedSubview:hdr];

    NSBox *sep = [[NSBox alloc] initWithFrame:NSZeroRect];
    sep.boxType = NSBoxSeparator;
    [sep.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [stack addArrangedSubview:sep];
    [sep.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-26.0].active = YES;

    if (outStack) *outStack = stack;
    return card;
}

static NSSlider *addSliderRowToStack(
    NSStackView *stack,
    NSString *title,
    double minV,
    double maxV,
    NSTextField *__strong *outValLbl,
    id target,
    SEL action)
{
    NSView *container = [[NSView alloc] initWithFrame:NSZeroRect];
    container.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *lbl = [NSTextField labelWithString:title];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    lbl.textColor = [NSColor colorWithWhite:0.80 alpha:1.0];
    [lbl setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSTextField *vl = [NSTextField labelWithString:@"--"];
    vl.translatesAutoresizingMaskIntoConstraints = NO;
    vl.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    vl.textColor = [NSColor colorWithSRGBRed:0.48 green:0.88 blue:0.80 alpha:1.0];
    vl.alignment = NSTextAlignmentRight;
    [vl setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSSlider *sl = [[NSSlider alloc] initWithFrame:NSZeroRect];
    sl.translatesAutoresizingMaskIntoConstraints = NO;
    sl.minValue = minV;
    sl.maxValue = maxV;
    sl.continuous = YES;
    sl.target = target;
    sl.action = action;

    [container addSubview:lbl];
    [container addSubview:vl];
    [container addSubview:sl];

    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:container.topAnchor],
        [lbl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [vl.centerYAnchor constraintEqualToAnchor:lbl.centerYAnchor],
        [vl.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [vl.leadingAnchor constraintGreaterThanOrEqualToAnchor:lbl.trailingAnchor constant:6.0],

        [sl.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:2.0],
        [sl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [sl.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [sl.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
    ]];

    [stack addArrangedSubview:container];
    [container.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-26.0].active = YES;

    if (outValLbl) *outValLbl = vl;
    return sl;
}

static NSStackView *addPopupRowToStack(NSStackView *stack, NSString *labelText, NSPopUpButton *popup)
{
    NSStackView *row = [[NSStackView alloc] initWithFrame:NSZeroRect];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 6.0;
    NSTextField *lbl = [NSTextField labelWithString:labelText];
    lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    lbl.textColor = [NSColor colorWithWhite:0.80 alpha:1.0];
    [lbl setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [popup setContentHuggingPriority:NSLayoutPriorityDefaultLow - 5 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [popup setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [row addArrangedSubview:lbl];
    [row addArrangedSubview:popup];
    [stack addArrangedSubview:row];
    [row.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-26.0].active = YES;
    return row;
}

/* -------------------------------------------------------------------------- */
/* Standalone Studio Rack Controller (Quick + Pro, Bilingual ZH / EN)         */
/* -------------------------------------------------------------------------- */

@interface CVPPanelController : NSWindowController <NSWindowDelegate>
@property (nonatomic, assign) uint64_t selectedInstanceID;
@property (nonatomic, strong) NSTimer *meterTimer;
@property (nonatomic, assign) BOOL proMode;
@property (nonatomic, assign) BOOL englishMode;
@property (nonatomic, assign) BOOL pinnedOnTop;
@property (nonatomic, assign) BOOL suppressCallbacks;

@property (nonatomic, assign) NSInteger activeABSlot;
@property (nonatomic, assign) cvp_params_t slotAParams;
@property (nonatomic, assign) cvp_params_t slotBParams;
@property (nonatomic, assign) BOOL slotBInitialized;
@property (nonatomic, assign) uint64_t abOwnerID;

/* Header */
@property (nonatomic, strong) NSPopUpButton *instancePopup;
@property (nonatomic, strong) NSPopUpButton *attachPopup;
@property (nonatomic, strong) NSSegmentedControl *modeSegment;
@property (nonatomic, strong) NSSegmentedControl *abSegment;
@property (nonatomic, strong) NSSegmentedControl *langSegment;
@property (nonatomic, strong) NSButton *pinCheck;
@property (nonatomic, strong) NSButton *bypassCheck;
@property (nonatomic, strong) NSPopUpButton *presetPopup;
@property (nonatomic, strong) NSPopUpButton *userSlotPopup;

@property (nonatomic, strong) CVPMeterStripView *meterView;

/* Quick Mode */
@property (nonatomic, strong) NSView *quickContainer;
@property (nonatomic, strong) NSSlider *qDenoiseSlider;
@property (nonatomic, strong) NSTextField *qDenoiseVal;
@property (nonatomic, strong) NSSegmentedControl *qEngineSegment;
@property (nonatomic, strong) NSSlider *qTargetSlider;
@property (nonatomic, strong) NSTextField *qTargetVal;
@property (nonatomic, strong) NSSlider *qCeilingSlider;
@property (nonatomic, strong) NSTextField *qCeilingVal;
@property (nonatomic, strong) NSButton *qCh1MonoCheck;
@property (nonatomic, strong) NSButton *qCantoPolishCheck;

/* Pro Mode */
@property (nonatomic, strong) NSView *proContainer;
@property (nonatomic, strong) NSPopUpButton *inputModePopup;
@property (nonatomic, strong) NSSlider *inputGainSlider;
@property (nonatomic, strong) NSTextField *inputGainVal;
@property (nonatomic, strong) NSSlider *hpfSlider;
@property (nonatomic, strong) NSTextField *hpfValLabel;

@property (nonatomic, strong) NSSlider *eqWarmthSlider;
@property (nonatomic, strong) NSTextField *eqWarmthVal;
@property (nonatomic, strong) NSSlider *eqMudSlider;
@property (nonatomic, strong) NSTextField *eqMudVal;
@property (nonatomic, strong) NSSlider *eqPresenceSlider;
@property (nonatomic, strong) NSTextField *eqPresenceVal;

@property (nonatomic, strong) NSButton *denoiseCheck;
@property (nonatomic, strong) NSPopUpButton *aiEnginePopup;
@property (nonatomic, strong) NSSlider *denoiseMixSlider;
@property (nonatomic, strong) NSTextField *denoiseMixLabel;
@property (nonatomic, strong) NSButton *gateCheck;
@property (nonatomic, strong) NSSlider *gateSlider;
@property (nonatomic, strong) NSTextField *gateValLabel;

@property (nonatomic, strong) NSButton *deesserCheck;
@property (nonatomic, strong) NSSlider *deesserSlider;
@property (nonatomic, strong) NSTextField *deesserVal;
@property (nonatomic, strong) NSPopUpButton *duckAttachPopup;
@property (nonatomic, strong) NSTextField *duckStatusLabel;

@property (nonatomic, strong) NSButton *agcCheck;
@property (nonatomic, strong) NSSlider *agcTargetSlider;
@property (nonatomic, strong) NSTextField *agcTargetLabel;
@property (nonatomic, strong) NSSlider *agcBoostSlider;
@property (nonatomic, strong) NSTextField *agcBoostLabel;
@property (nonatomic, strong) NSSlider *agcCutSlider;
@property (nonatomic, strong) NSTextField *agcCutLabel;
@property (nonatomic, strong) NSSlider *agcGateSlider;
@property (nonatomic, strong) NSTextField *agcGateLabel;
@property (nonatomic, strong) NSPopUpButton *agcSpeedPopup;

@property (nonatomic, strong) NSButton *limCheck;
@property (nonatomic, strong) NSSlider *limCeilingSlider;
@property (nonatomic, strong) NSTextField *limCeilingLabel;
@property (nonatomic, strong) NSSlider *limReleaseSlider;
@property (nonatomic, strong) NSTextField *limReleaseLabel;

- (void)reloadInstancesSelecting:(uint64_t)preferredID;
- (void)syncControlsFromEngine;
- (void)applyUIMode:(BOOL)pro;
- (void)setEnglishLanguage:(BOOL)english;
@end

static CVPPanelController *g_panel = nil;

@implementation CVPPanelController

- (NSURL *)appSupportFile:(NSString *)filename
{
    NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: NSHomeDirectory();
    NSString *folder = [base stringByAppendingPathComponent:@"KinFxVoicePro"];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:filename]];
}

- (void)loadUIPrefs
{
    NSString *sysLang = [NSLocale preferredLanguages].firstObject ?: @"en";
    _englishMode = ![sysLang hasPrefix:@"zh"];
    _proMode = YES;
    _pinnedOnTop = YES;

    NSData *d = [NSData dataWithContentsOfURL:[self appSupportFile:@"ui_prefs.json"]];
    if (d) {
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            if ([j[@"lang"] isEqualToString:@"en"]) _englishMode = YES;
            else if ([j[@"lang"] isEqualToString:@"zh"]) _englishMode = NO;
            if (j[@"pro_mode"]) _proMode = [j[@"pro_mode"] boolValue];
        }
    }
}

- (void)saveUIPrefs
{
    NSDictionary *j = @{
        @"lang": self.englishMode ? @"en" : @"zh",
        @"pro_mode": @(self.proMode),
    };
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted error:nil];
    [d writeToURL:[self appSupportFile:@"ui_prefs.json"] atomically:YES];
}

- (instancetype)init
{
    NSRect winRect = NSMakeRect(0, 0, 960, 730);
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:winRect
                                                styleMask:(NSWindowStyleMaskTitled |
                                                           NSWindowStyleMaskClosable |
                                                           NSWindowStyleMaskMiniaturizable |
                                                           NSWindowStyleMaskResizable)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.backgroundColor = [NSColor colorWithSRGBRed:0.070 green:0.082 blue:0.108 alpha:1.0];
    panel.floatingPanel = YES;
    panel.hidesOnDeactivate = NO;
    panel.level = NSFloatingWindowLevel;
    panel.minSize = NSMakeSize(900, 520);
    [panel center];

    self = [super initWithWindow:panel];
    if (self) {
        panel.delegate = self;
        _activeABSlot = 0;
        cvp_params_default(&_slotAParams);
        cvp_params_default(&_slotBParams);
        [self loadUIPrefs];
        [self buildUI];
    }
    return self;
}

- (void)buildUI
{
    NSView *root = self.window.contentView;
    for (NSView *sub in [root.subviews copy]) {
        [sub removeFromSuperview];
    }
    root.appearance = self.window.appearance;
    self.window.title = LSTR(@"KinFx Voice Pro v2.0 — Apple Neural AI · 廣播級音訊工作站",
                             @"KinFx Voice Pro v2.0 — Apple Neural AI · Broadcast Vocal Rack");

    NSStackView *mainStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    mainStack.translatesAutoresizingMaskIntoConstraints = NO;
    mainStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    mainStack.alignment = NSLayoutAttributeLeading;
    mainStack.spacing = 10.0;
    mainStack.edgeInsets = NSEdgeInsetsMake(12.0, 14.0, 14.0, 14.0);
    [root addSubview:mainStack];

    [NSLayoutConstraint activateConstraints:@[
        [mainStack.topAnchor constraintEqualToAnchor:root.topAnchor],
        [mainStack.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [mainStack.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [mainStack.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    ]];

    /* --- Row 1: Target, Attach, Mode Switch, A/B, Pin, Bypass --- */
    NSStackView *row1 = [[NSStackView alloc] initWithFrame:NSZeroRect];
    row1.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row1.alignment = NSLayoutAttributeCenterY;
    row1.spacing = 8.0;

    NSTextField *srcTag = [NSTextField labelWithString:LSTR(@"處理目標", @"Target")];
    srcTag.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold];
    srcTag.textColor = [NSColor colorWithWhite:0.78 alpha:1.0];
    [srcTag setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.instancePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.instancePopup.target = self;
    self.instancePopup.action = @selector(onInstanceChanged:);
    [self.instancePopup setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.attachPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [self.attachPopup addItemWithTitle:LSTR(@"＋ 加到音訊來源...", @"+ Attach to Source...")];
    self.attachPopup.target = self;
    self.attachPopup.action = @selector(onAttachSource:);
    [self.attachPopup.widthAnchor constraintEqualToConstant:170.0].active = YES;

    self.modeSegment = [NSSegmentedControl segmentedControlWithLabels:@[
        LSTR(@"簡易模式", @"Quick"),
        LSTR(@"專業模式", @"Pro Rack")
    ]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:self
                                                               action:@selector(onModeChanged:)];
    self.modeSegment.selectedSegment = self.proMode ? 1 : 0;
    [self.modeSegment setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.abSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"A", @"B"]
                                                       trackingMode:NSSegmentSwitchTrackingSelectOne
                                                             target:self
                                                             action:@selector(onABChanged:)];
    self.abSegment.selectedSegment = self.activeABSlot;
    [self.abSegment setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.pinCheck = [NSButton checkboxWithTitle:LSTR(@"置頂", @"Pin") target:self action:@selector(onPinToggle:)];
    self.pinCheck.state = self.pinnedOnTop ? NSControlStateValueOn : NSControlStateValueOff;
    [self.pinCheck setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.bypassCheck = [NSButton checkboxWithTitle:@"Bypass" target:self action:@selector(onProParamChanged:)];
    [self.bypassCheck setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    [row1 addArrangedSubview:srcTag];
    [row1 addArrangedSubview:self.instancePopup];
    [row1 addArrangedSubview:self.attachPopup];
    [row1 addArrangedSubview:self.modeSegment];
    [row1 addArrangedSubview:self.abSegment];
    [row1 addArrangedSubview:self.pinCheck];
    [row1 addArrangedSubview:self.bypassCheck];
    [mainStack addArrangedSubview:row1];
    [row1.widthAnchor constraintEqualToAnchor:mainStack.widthAnchor constant:-28.0].active = YES;

    /* --- Row 2: Built-in Presets + User Slots + Language + Rescan --- */
    NSStackView *row2 = [[NSStackView alloc] initWithFrame:NSZeroRect];
    row2.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row2.alignment = NSLayoutAttributeCenterY;
    row2.spacing = 8.0;

    NSTextField *preTag = [NSTextField labelWithString:LSTR(@"場景預設", @"Preset")];
    preTag.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold];
    preTag.textColor = [NSColor colorWithWhite:0.78 alpha:1.0];
    [preTag setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.presetPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.presetPopup addItemsWithTitles:@[
        LSTR(@"YouTube 講解 (Audient iD14 推薦)", @"YouTube Vocal (Audient iD14)"),
        LSTR(@"深夜細聲錄片 (+20dB 雙引擎降噪)", @"Quiet Late-Night (+20dB Dual AI)"),
        LSTR(@"激情直播防爆音 (低延遲極速保護)", @"Live Stream Anti-Peak (Low Latency)"),
        LSTR(@"錄音室 Podcast 暖厚人聲", @"Studio Podcast Warm Vocal"),
        LSTR(@"原生直出 (Bypass)", @"Clean Bypass")
    ]];
    self.presetPopup.target = self;
    self.presetPopup.action = @selector(onPresetChanged:);
    [self.presetPopup setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.userSlotPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.userSlotPopup addItemsWithTitles:@[
        LSTR(@"自訂檔位 1", @"User Slot 1"),
        LSTR(@"自訂檔位 2", @"User Slot 2"),
        LSTR(@"自訂檔位 3", @"User Slot 3")
    ]];
    [self.userSlotPopup.widthAnchor constraintEqualToConstant:110.0].active = YES;

    NSButton *saveUserBtn = [NSButton buttonWithTitle:LSTR(@"儲存", @"Save") target:self action:@selector(onSaveUserPreset:)];
    saveUserBtn.bezelStyle = NSBezelStyleRounded;
    NSButton *loadUserBtn = [NSButton buttonWithTitle:LSTR(@"載入", @"Load") target:self action:@selector(onLoadUserPreset:)];
    loadUserBtn.bezelStyle = NSBezelStyleRounded;

    self.langSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"繁中", @"EN"]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:self
                                                               action:@selector(onLangChanged:)];
    self.langSegment.selectedSegment = self.englishMode ? 1 : 0;
    [self.langSegment setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSButton *refreshBtn = [NSButton buttonWithTitle:LSTR(@"重掃來源", @"Rescan") target:self action:@selector(onRefreshSources:)];
    refreshBtn.bezelStyle = NSBezelStyleRounded;

    NSView *spacer = [[NSView alloc] initWithFrame:NSZeroRect];
    [spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow - 10 forOrientation:NSLayoutConstraintOrientationHorizontal];

    [row2 addArrangedSubview:preTag];
    [row2 addArrangedSubview:self.presetPopup];
    [row2 addArrangedSubview:self.userSlotPopup];
    [row2 addArrangedSubview:saveUserBtn];
    [row2 addArrangedSubview:loadUserBtn];
    [row2 addArrangedSubview:spacer];
    [row2 addArrangedSubview:self.langSegment];
    [row2 addArrangedSubview:refreshBtn];
    [mainStack addArrangedSubview:row2];
    [row2.widthAnchor constraintEqualToAnchor:mainStack.widthAnchor constant:-28.0].active = YES;
    [self.presetPopup.widthAnchor constraintEqualToAnchor:self.instancePopup.widthAnchor].active = YES;

    /* --- Row 3: Broadcast Meters + 3s Rolling Waveform Scope --- */
    self.meterView = [[CVPMeterStripView alloc] initWithFrame:NSZeroRect];
    self.meterView.translatesAutoresizingMaskIntoConstraints = NO;
    self.meterView.englishMode = self.englishMode;
    [self.meterView.heightAnchor constraintEqualToConstant:114.0].active = YES;
    [mainStack addArrangedSubview:self.meterView];
    [self.meterView.widthAnchor constraintEqualToAnchor:mainStack.widthAnchor constant:-28.0].active = YES;

    [self buildQuickViewInStack:mainStack];
    [self buildProViewInStack:mainStack];
    [self applyUIMode:self.proMode];
}

- (void)buildQuickViewInStack:(NSStackView *)mainStack
{
    NSStackView *qStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    qStack.translatesAutoresizingMaskIntoConstraints = NO;
    qStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    qStack.alignment = NSLayoutAttributeLeading;
    qStack.spacing = 12.0;

    NSStackView *sP = nil;
    NSView *pCard = makeRackCardWithStack(LSTR(@"步驟 1 · 一鍵套用錄音場景", @"Step 1 · One-Click Scene Presets"), &sP);
    NSStackView *btnRow = [[NSStackView alloc] initWithFrame:NSZeroRect];
    btnRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    btnRow.distribution = NSStackViewDistributionFillEqually;
    btnRow.spacing = 10.0;
    NSArray *titles = @[
        LSTR(@"YouTube 講解 (iD14)", @"YouTube Vocal (iD14)"),
        LSTR(@"深夜細聲錄片 (+20dB)", @"Late Night (+20dB)"),
        LSTR(@"激情直播防爆音", @"Live Anti-Peak"),
        LSTR(@"Podcast 暖厚人聲", @"Warm Podcast")
    ];
    for (NSInteger i = 0; i < 4; i++) {
        NSButton *b = [NSButton buttonWithTitle:titles[i] target:self action:@selector(onQuickPresetBtn:)];
        b.bezelStyle = NSBezelStyleRounded;
        b.tag = i;
        [b.heightAnchor constraintEqualToConstant:32.0].active = YES;
        [btnRow addArrangedSubview:b];
    }
    [sP addArrangedSubview:btnRow];
    [btnRow.widthAnchor constraintEqualToAnchor:sP.widthAnchor constant:-26.0].active = YES;
    [qStack addArrangedSubview:pCard];
    [pCard.widthAnchor constraintEqualToAnchor:qStack.widthAnchor].active = YES;

    NSStackView *cols = [[NSStackView alloc] initWithFrame:NSZeroRect];
    cols.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    cols.distribution = NSStackViewDistributionFillEqually;
    cols.alignment = NSLayoutAttributeTop;
    cols.spacing = 12.0;

    NSStackView *sL = nil, *sR = nil;
    NSView *cL = makeRackCardWithStack(LSTR(@"步驟 2 · AI 降噪與自動音量微調", @"Step 2 · AI Denoise & Auto Level"), &sL);
    NSView *cR = makeRackCardWithStack(LSTR(@"步驟 3 · 防爆音與 iD14 快速修復", @"Step 3 · Limiter & Quick Fixes"), &sR);

    self.qEngineSegment = [NSSegmentedControl segmentedControlWithLabels:@[
        LSTR(@"RNNoise (低延遲)", @"RNNoise (Low Latency)"),
        LSTR(@"Apple Neural (強效去回音)", @"Apple ANE (De-Reverb)"),
        LSTR(@"雙引擎", @"Hybrid")
    ]
                                                            trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                  target:self
                                                                  action:@selector(onQuickParamChanged:)];
    [sL addArrangedSubview:self.qEngineSegment];
    [self.qEngineSegment.widthAnchor constraintEqualToAnchor:sL.widthAnchor constant:-26.0].active = YES;

    NSTextField *qv1 = nil, *qv2 = nil, *qv3 = nil;
    self.qDenoiseSlider = addSliderRowToStack(sL, LSTR(@"AI 降噪強度", @"AI Denoise Strength"), 0, 100, &qv1, self, @selector(onQuickParamChanged:));
    self.qDenoiseVal = qv1;
    self.qTargetSlider = addSliderRowToStack(sL, LSTR(@"自動音量目標 (自動加大或減細聲)", @"Target Loudness (Auto Boost / Cut)"), -24, -10, &qv2, self, @selector(onQuickParamChanged:));
    self.qTargetVal = qv2;

    self.qCeilingSlider = addSliderRowToStack(sR, LSTR(@"峰值防爆天花板 (Limiter Ceiling)", @"Peak Protection Ceiling (dBTP)"), -6.0, -0.1, &qv3, self, @selector(onQuickParamChanged:));
    self.qCeilingVal = qv3;

    self.qCh1MonoCheck = [NSButton checkboxWithTitle:LSTR(@"修復 Audient iD14 單支咪只得左聲道 (Ch1 → 雙聲道)", @"Fix Single-Mic Left-Only Input (Ch1 -> Dual Mono)") target:self action:@selector(onQuickParamChanged:)];
    [sR addArrangedSubview:self.qCh1MonoCheck];

    self.qCantoPolishCheck = [NSButton checkboxWithTitle:LSTR(@"開啟廣播人聲美化 (暖厚清亮 EQ + 動態去齒音)", @"Broadcast Vocal Polish (3-Band EQ + Dynamic De-Esser)") target:self action:@selector(onQuickParamChanged:)];
    [sR addArrangedSubview:self.qCantoPolishCheck];

    [cols addArrangedSubview:cL];
    [cols addArrangedSubview:cR];
    [cL.heightAnchor constraintEqualToAnchor:cR.heightAnchor].active = YES;
    [qStack addArrangedSubview:cols];
    [cols.widthAnchor constraintEqualToAnchor:qStack.widthAnchor].active = YES;

    self.quickContainer = qStack;
    [mainStack addArrangedSubview:qStack];
    [qStack.widthAnchor constraintEqualToAnchor:mainStack.widthAnchor constant:-28.0].active = YES;
}

- (void)buildProViewInStack:(NSStackView *)mainStack
{
    NSStackView *proCols = [[NSStackView alloc] initWithFrame:NSZeroRect];
    proCols.translatesAutoresizingMaskIntoConstraints = NO;
    proCols.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    proCols.distribution = NSStackViewDistributionFillEqually;
    proCols.alignment = NSLayoutAttributeTop;
    proCols.spacing = 10.0;

    /* --- Column 1: Input/HPF + 3-Band Broadcast EQ --- */
    NSStackView *col1 = [[NSStackView alloc] initWithFrame:NSZeroRect];
    col1.orientation = NSUserInterfaceLayoutOrientationVertical;
    col1.alignment = NSLayoutAttributeLeading;
    col1.spacing = 10.0;

    NSStackView *s1 = nil, *s2 = nil;
    NSView *c1 = makeRackCardWithStack(LSTR(@"1. 輸入路由 & 高通濾波", @"1. Input Routing & HPF"), &s1);
    NSView *c2 = makeRackCardWithStack(LSTR(@"2. 廣播人聲 EQ (3-Band)", @"2. Broadcast Vocal EQ (3-Band)"), &s2);

    self.inputModePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.inputModePopup addItemsWithTitles:@[
        LSTR(@"立體聲 (Stereo)", @"Stereo (Original)"),
        LSTR(@"Ch1 → 雙聲道 (iD14)", @"Ch1 -> Dual Mono (iD14)"),
        LSTR(@"Ch2 → 雙聲道", @"Ch2 -> Dual Mono"),
        LSTR(@"L+R 合併單聲道", @"L+R Mono Sum")
    ]];
    self.inputModePopup.target = self;
    self.inputModePopup.action = @selector(onProParamChanged:);
    addPopupRowToStack(s1, LSTR(@"聲道", @"Route"), self.inputModePopup);

    NSTextField *igV = nil, *hpfV = nil;
    self.inputGainSlider = addSliderRowToStack(s1, LSTR(@"輸入增益 Trim (Pre-Gain)", @"Input Pre-Gain Trim"), -12, 18, &igV, self, @selector(onProParamChanged:));
    self.inputGainVal = igV;
    self.hpfSlider = addSliderRowToStack(s1, LSTR(@"高通濾波 HPF（去枱面震動）", @"High-Pass Filter (Rumble Cut)"), 0, 150, &hpfV, self, @selector(onProParamChanged:));
    self.hpfValLabel = hpfV;

    NSTextField *ewV = nil, *emV = nil, *epV = nil;
    self.eqWarmthSlider = addSliderRowToStack(s2, LSTR(@"低頻厚度 Warmth (180 Hz)", @"Low Warmth (180 Hz)"), -6, 9, &ewV, self, @selector(onProParamChanged:));
    self.eqWarmthVal = ewV;
    self.eqMudSlider = addSliderRowToStack(s2, LSTR(@"去濁去鼻音 Mud (350 Hz)", @"Boxiness / Mud Cut (350 Hz)"), -9, 6, &emV, self, @selector(onProParamChanged:));
    self.eqMudVal = emV;
    self.eqPresenceSlider = addSliderRowToStack(s2, LSTR(@"人聲清晰度 Presence (3.5 kHz)", @"Vocal Presence (3.5 kHz)"), -6, 9, &epV, self, @selector(onProParamChanged:));
    self.eqPresenceVal = epV;

    [col1 addArrangedSubview:c1];
    [col1 addArrangedSubview:c2];
    [c1.widthAnchor constraintEqualToAnchor:col1.widthAnchor].active = YES;
    [c2.widthAnchor constraintEqualToAnchor:col1.widthAnchor].active = YES;

    /* --- Column 2: AI Denoise/Gate + De-Esser/BGM Auto-Duck --- */
    NSStackView *col2 = [[NSStackView alloc] initWithFrame:NSZeroRect];
    col2.orientation = NSUserInterfaceLayoutOrientationVertical;
    col2.alignment = NSLayoutAttributeLeading;
    col2.spacing = 10.0;

    NSStackView *s3 = nil, *s4 = nil;
    NSView *c3 = makeRackCardWithStack(LSTR(@"3. AI 降噪 & 語音降噪門", @"3. AI Denoise & Noise Gate"), &s3);
    NSView *c4 = makeRackCardWithStack(LSTR(@"4. 動態去齒音 & BGM 自動閃避", @"4. De-Esser & BGM Auto-Duck"), &s4);

    self.denoiseCheck = [NSButton checkboxWithTitle:LSTR(@"啟用 AI 語音降噪", @"Enable AI Voice Denoise") target:self action:@selector(onProParamChanged:)];
    [s3 addArrangedSubview:self.denoiseCheck];

    self.aiEnginePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.aiEnginePopup addItemsWithTitles:@[
        LSTR(@"RNNoise (低延遲 CPU)", @"RNNoise (Low-Latency CPU)"),
        LSTR(@"Apple Neural (強效＋去回音)", @"Apple Neural Engine (De-Reverb)"),
        LSTR(@"雙引擎串聯 (最強淨化)", @"Hybrid Dual-Engine")
    ]];
    self.aiEnginePopup.target = self;
    self.aiEnginePopup.action = @selector(onProParamChanged:);
    addPopupRowToStack(s3, LSTR(@"引擎", @"Engine"), self.aiEnginePopup);

    NSTextField *dmV = nil, *gtV = nil;
    self.denoiseMixSlider = addSliderRowToStack(s3, LSTR(@"降噪強度 (Wet/Dry)", @"Denoise Mix (Wet/Dry)"), 0, 100, &dmV, self, @selector(onProParamChanged:));
    self.denoiseMixLabel = dmV;
    self.gateCheck = [NSButton checkboxWithTitle:LSTR(@"啟用平滑語音降噪門", @"Enable Smooth Noise Gate") target:self action:@selector(onProParamChanged:)];
    [s3 addArrangedSubview:self.gateCheck];
    self.gateSlider = addSliderRowToStack(s3, LSTR(@"降噪門檻 (dBFS)", @"Gate Threshold (dBFS)"), -70, -25, &gtV, self, @selector(onProParamChanged:));
    self.gateValLabel = gtV;

    self.deesserCheck = [NSButton checkboxWithTitle:LSTR(@"啟用動態去齒音 (De-Esser)", @"Enable Dynamic De-Esser") target:self action:@selector(onProParamChanged:)];
    [s4 addArrangedSubview:self.deesserCheck];
    NSTextField *dsV = nil;
    self.deesserSlider = addSliderRowToStack(s4, LSTR(@"去齒音強度 (5.5–8.5 kHz)", @"Sibilance Reduction (5.5-8.5 kHz)"), 0, 100, &dsV, self, @selector(onProParamChanged:));
    self.deesserVal = dsV;

    NSBox *sep4 = [[NSBox alloc] initWithFrame:NSZeroRect];
    sep4.boxType = NSBoxSeparator;
    [sep4.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [s4 addArrangedSubview:sep4];
    [sep4.widthAnchor constraintEqualToAnchor:s4.widthAnchor constant:-26.0].active = YES;

    self.duckAttachPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [self.duckAttachPopup addItemWithTitle:LSTR(@"＋ 套用 BGM 閃避到音軌...", @"+ Attach BGM Ducking to Track...")];
    self.duckAttachPopup.target = self;
    self.duckAttachPopup.action = @selector(onAttachDuck:);
    [s4 addArrangedSubview:self.duckAttachPopup];
    [self.duckAttachPopup.widthAnchor constraintEqualToAnchor:s4.widthAnchor constant:-26.0].active = YES;

    self.duckStatusLabel = [NSTextField labelWithString:LSTR(@"未連結音樂軌 · 講嘢自動壓低 -8 dB", @"No music track linked · Ducks -8 dB on speech")];
    self.duckStatusLabel.font = [NSFont systemFontOfSize:10.5];
    self.duckStatusLabel.textColor = [NSColor colorWithWhite:0.65 alpha:1.0];
    [s4 addArrangedSubview:self.duckStatusLabel];

    [col2 addArrangedSubview:c3];
    [col2 addArrangedSubview:c4];
    [c3.widthAnchor constraintEqualToAnchor:col2.widthAnchor].active = YES;
    [c4.widthAnchor constraintEqualToAnchor:col2.widthAnchor].active = YES;

    /* --- Column 3: BS.1770 Auto Gain + Lookahead Limiter --- */
    NSStackView *col3 = [[NSStackView alloc] initWithFrame:NSZeroRect];
    col3.orientation = NSUserInterfaceLayoutOrientationVertical;
    col3.alignment = NSLayoutAttributeLeading;
    col3.spacing = 10.0;

    NSStackView *s5 = nil, *s6 = nil;
    NSView *c5 = makeRackCardWithStack(LSTR(@"5. BS.1770 自動音量平衡", @"5. BS.1770 Auto Gain (AGC)"), &s5);
    NSView *c6 = makeRackCardWithStack(LSTR(@"6. 前瞻峰值限制器 (Limiter)", @"6. Lookahead True-Peak Limiter"), &s6);

    self.agcCheck = [NSButton checkboxWithTitle:LSTR(@"啟用智能音量追平 (Silence-Freeze)", @"Enable Silence-Freeze Auto Gain") target:self action:@selector(onProParamChanged:)];
    [s5 addArrangedSubview:self.agcCheck];

    NSTextField *lT = nil, *lB = nil, *lC = nil, *lG = nil;
    self.agcTargetSlider = addSliderRowToStack(s5, LSTR(@"目標響度 (LUFS)", @"Target Loudness (LUFS)"), -24, -10, &lT, self, @selector(onProParamChanged:));
    self.agcTargetLabel = lT;
    self.agcBoostSlider = addSliderRowToStack(s5, LSTR(@"最大自動加聲 (Max Boost)", @"Max Auto Boost"), 0, 24, &lB, self, @selector(onProParamChanged:));
    self.agcBoostLabel = lB;
    self.agcCutSlider = addSliderRowToStack(s5, LSTR(@"最大自動減聲 (Max Cut)", @"Max Auto Cut"), 0, 18, &lC, self, @selector(onProParamChanged:));
    self.agcCutLabel = lC;
    self.agcGateSlider = addSliderRowToStack(s5, LSTR(@"靜音防拉噪門檻", @"Silence Freeze Gate"), -65, -30, &lG, self, @selector(onProParamChanged:));
    self.agcGateLabel = lG;

    self.agcSpeedPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.agcSpeedPopup addItemsWithTitles:@[
        LSTR(@"平順慢調 (Slow)", @"Smooth (Slow)"),
        LSTR(@"廣播標準 (Broadcast)", @"Broadcast (Standard)"),
        LSTR(@"快速追聲 (Fast)", @"Responsive (Fast)")
    ]];
    self.agcSpeedPopup.target = self;
    self.agcSpeedPopup.action = @selector(onProParamChanged:);
    addPopupRowToStack(s5, LSTR(@"速度", @"Speed"), self.agcSpeedPopup);

    self.limCheck = [NSButton checkboxWithTitle:LSTR(@"啟用 3ms 前瞻硬頂峰值保護", @"Enable 3ms Lookahead Ceiling") target:self action:@selector(onProParamChanged:)];
    [s6 addArrangedSubview:self.limCheck];

    NSTextField *lCeil = nil, *lRel = nil;
    self.limCeilingSlider = addSliderRowToStack(s6, LSTR(@"峰值天花板 Ceiling (dBTP)", @"Ceiling (dBTP)"), -6.0, -0.1, &lCeil, self, @selector(onProParamChanged:));
    self.limCeilingLabel = lCeil;
    self.limReleaseSlider = addSliderRowToStack(s6, LSTR(@"釋放時間 Release (ms)", @"Release Time (ms)"), 20, 300, &lRel, self, @selector(onProParamChanged:));
    self.limReleaseLabel = lRel;

    [col3 addArrangedSubview:c5];
    [col3 addArrangedSubview:c6];
    [c5.widthAnchor constraintEqualToAnchor:col3.widthAnchor].active = YES;
    [c6.widthAnchor constraintEqualToAnchor:col3.widthAnchor].active = YES;

    [proCols addArrangedSubview:col1];
    [proCols addArrangedSubview:col2];
    [proCols addArrangedSubview:col3];
    [col1.heightAnchor constraintEqualToAnchor:col3.heightAnchor].active = YES;
    [col2.heightAnchor constraintEqualToAnchor:col3.heightAnchor].active = YES;
    [c2.heightAnchor constraintGreaterThanOrEqualToAnchor:c6.heightAnchor].active = YES;
    [c4.heightAnchor constraintGreaterThanOrEqualToAnchor:c6.heightAnchor].active = YES;

    self.proContainer = proCols;
    [mainStack addArrangedSubview:proCols];
    [proCols.widthAnchor constraintEqualToAnchor:mainStack.widthAnchor constant:-28.0].active = YES;
}

- (void)applyUIMode:(BOOL)pro
{
    self.proMode = pro;
    self.quickContainer.hidden = pro;
    self.proContainer.hidden = !pro;
    self.modeSegment.selectedSegment = pro ? 1 : 0;

    NSRect f = self.window.frame;
    CGFloat targetH = pro ? 730.0 : 530.0;
    CGFloat deltaH = targetH - f.size.height;
    f.origin.y -= deltaH;
    f.size.height = targetH;
    f.size.width = MAX(f.size.width, 960.0);
    [self.window setFrame:f display:YES animate:NO];
    [self saveUIPrefs];
}

- (void)setEnglishLanguage:(BOOL)english
{
    self.englishMode = english;
    [self saveUIPrefs];
    [self buildUI];
    [self reloadInstancesSelecting:self.selectedInstanceID];
}

- (void)onLangChanged:(id)sender
{
    (void)sender;
    [self setEnglishLanguage:(self.langSegment.selectedSegment == 1)];
}

- (void)startMeterTimer
{
    if (self.meterTimer) return;
    __weak CVPPanelController *weakSelf = self;
    self.meterTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0) repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        CVPPanelController *strongSelf = weakSelf;
        if (!strongSelf) return;
        cvp_telemetry_snapshot_t snap;
        if (strongSelf.selectedInstanceID != 0 && cvp_bridge_get_telemetry(strongSelf.selectedInstanceID, &snap) && snap.valid) {
            strongSelf.meterView.active = YES;
            strongSelf.meterView.inputPeakDB = snap.input_peak_db;
            strongSelf.meterView.outputPeakDB = snap.output_peak_db;
            strongSelf.meterView.outputLUFSDB = snap.output_lufs_db;
            strongSelf.meterView.denoiseVAD = snap.denoise_vad;
            strongSelf.meterView.deesserGRDB = snap.deesser_gr_db;
            strongSelf.meterView.agcGainDB = snap.agc_gain_db;
            strongSelf.meterView.limiterGRDB = snap.limiter_gr_db;
            strongSelf.meterView.sampleRate = snap.sample_rate;
            strongSelf.meterView.channels = snap.channels;
            strongSelf.meterView.appleAIReady = snap.apple_ai_ready;
            strongSelf.meterView.duckingActive = snap.voice_ducking_active;
            [strongSelf.meterView setScopeIn:snap.scope_in_db out:snap.scope_out_db];
        } else {
            strongSelf.meterView.active = NO;
        }
        [strongSelf.meterView setNeedsDisplay:YES];
    }];
}

- (void)stopMeterTimer
{
    [self.meterTimer invalidate];
    self.meterTimer = nil;
}

- (void)reloadInstancesSelecting:(uint64_t)preferredID
{
    cvp_instance_info_t infos[32];
    memset(infos, 0, sizeof(infos));
    size_t n = cvp_bridge_list_instances(infos, 32);

    [self.instancePopup removeAllItems];
    if (n == 0) {
        [self.instancePopup addItemWithTitle:LSTR(@"未有來源加入 KinFx Voice Pro", @"No source using KinFx Voice Pro")];
        self.instancePopup.lastItem.tag = 0;
        self.selectedInstanceID = 0;
    } else {
        NSInteger selectIdx = 0;
        for (size_t i = 0; i < n; i++) {
            NSString *lbl = [NSString stringWithUTF8String:infos[i].label];
            [self.instancePopup addItemWithTitle:lbl ?: @"Filter"];
            self.instancePopup.lastItem.tag = (NSInteger)infos[i].id;
            if (preferredID != 0 && infos[i].id == preferredID) selectIdx = (NSInteger)i;
            else if (preferredID == 0 && infos[i].id == self.selectedInstanceID) selectIdx = (NSInteger)i;
        }
        [self.instancePopup selectItemAtIndex:selectIdx];
        self.selectedInstanceID = (uint64_t)self.instancePopup.selectedItem.tag;
    }

    [self.attachPopup removeAllItems];
    [self.attachPopup addItemWithTitle:LSTR(@"＋ 加到音訊來源...", @"+ Attach to Source...")];
    [self.duckAttachPopup removeAllItems];
    [self.duckAttachPopup addItemWithTitle:LSTR(@"＋ 套用 BGM 閃避到音軌...", @"+ Attach BGM Ducking to Track...")];

    cvp_audio_source_info_t srcs[64];
    memset(srcs, 0, sizeof(srcs));
    size_t sn = cvp_bridge_list_audio_sources(srcs, 64);
    int duckCount = 0;
    if (sn == 0) {
        NSString *noneTxt = LSTR(@"（未偵測到音訊來源）", @"(No audio sources detected)");
        [self.attachPopup addItemWithTitle:noneTxt];
        self.attachPopup.lastItem.enabled = NO;
        [self.duckAttachPopup addItemWithTitle:noneTxt];
        self.duckAttachPopup.lastItem.enabled = NO;
    } else {
        for (size_t i = 0; i < sn; i++) {
            NSString *name = [NSString stringWithUTF8String:srcs[i].name] ?: @"Audio Source";
            NSString *attachTitle = srcs[i].has_filter
                                        ? [NSString stringWithFormat:@"%@ (%@)", name, LSTR(@"已套用", @"Active")]
                                        : name;
            [self.attachPopup addItemWithTitle:attachTitle];
            self.attachPopup.lastItem.representedObject = name;

            NSString *duckTitle = srcs[i].has_duck_filter
                                      ? [NSString stringWithFormat:@"%@ (%@)", name, LSTR(@"已開啟閃避", @"Ducking")]
                                      : name;
            [self.duckAttachPopup addItemWithTitle:duckTitle];
            self.duckAttachPopup.lastItem.representedObject = name;
            if (srcs[i].has_duck_filter) duckCount++;
        }
    }
    self.duckStatusLabel.stringValue = duckCount > 0
                                           ? (self.englishMode
                                                  ? [NSString stringWithFormat:@"Linked %d track(s) · Ducks -8 dB on speech", duckCount]
                                                  : [NSString stringWithFormat:@"已連結 %d 條音樂軌 · 講嘢自動壓低 -8 dB", duckCount])
                                           : LSTR(@"未連結音樂軌 · 講嘢自動壓低 -8 dB", @"No music track linked · Ducks -8 dB on speech");

    [self syncControlsFromEngine];
}

- (void)syncControlsFromEngine
{
    cvp_params_t p;
    if (self.selectedInstanceID == 0 || !cvp_bridge_get_params(self.selectedInstanceID, &p)) {
        cvp_params_default(&p);
    }

    if (self.abOwnerID != self.selectedInstanceID) {
        /* A/B slots describe one filter; never carry them over to another. */
        self.abOwnerID = self.selectedInstanceID;
        self.activeABSlot = 0;
        self.slotBInitialized = NO;
        self.slotBParams = p;
        self.abSegment.selectedSegment = 0;
    }

    if (self.activeABSlot == 0) self.slotAParams = p;
    else self.slotBParams = p;

    self.suppressCallbacks = YES;

    self.bypassCheck.state = p.bypass ? NSControlStateValueOn : NSControlStateValueOff;
    [self.inputModePopup selectItemAtIndex:MAX(0, MIN(3, p.input_mode))];
    self.inputGainSlider.doubleValue = p.input_gain_db;
    self.hpfSlider.doubleValue = p.hpf_hz;
    self.eqWarmthSlider.doubleValue = p.eq_warmth_db;
    self.eqMudSlider.doubleValue = p.eq_mud_db;
    self.eqPresenceSlider.doubleValue = p.eq_presence_db;

    self.denoiseCheck.state = p.denoise_enabled ? NSControlStateValueOn : NSControlStateValueOff;
    [self.aiEnginePopup selectItemAtIndex:MAX(0, MIN(2, p.ai_engine))];
    self.denoiseMixSlider.doubleValue = p.denoise_mix * 100.0;
    self.gateCheck.state = p.gate_enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.gateSlider.doubleValue = p.gate_threshold_db;

    self.deesserCheck.state = p.deesser_enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.deesserSlider.doubleValue = p.deesser_amount * 100.0;

    self.agcCheck.state = p.agc_enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.agcTargetSlider.doubleValue = p.agc_target_db;
    self.agcBoostSlider.doubleValue = p.agc_max_boost_db;
    self.agcCutSlider.doubleValue = p.agc_max_cut_db;
    self.agcGateSlider.doubleValue = p.agc_gate_db;
    [self.agcSpeedPopup selectItemAtIndex:MAX(0, MIN(2, p.agc_speed))];

    self.limCheck.state = p.limiter_enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.limCeilingSlider.doubleValue = p.limiter_ceiling_db;
    self.limReleaseSlider.doubleValue = p.limiter_release_ms;

    self.qDenoiseSlider.doubleValue = p.denoise_enabled ? p.denoise_mix * 100.0 : 0.0;
    self.qEngineSegment.selectedSegment = MAX(0, MIN(2, p.ai_engine));
    self.qTargetSlider.doubleValue = p.agc_target_db;
    self.qCeilingSlider.doubleValue = p.limiter_ceiling_db;
    self.qCh1MonoCheck.state = (p.input_mode == CVP_INPUT_CH1_DUAL) ? NSControlStateValueOn : NSControlStateValueOff;
    self.qCantoPolishCheck.state = (p.deesser_enabled && p.eq_presence_db >= 0.5f) ? NSControlStateValueOn : NSControlStateValueOff;

    self.meterView.aiEngine = p.ai_engine;
    self.meterView.targetLUFS = p.agc_target_db;
    self.meterView.ceilingDB = p.limiter_ceiling_db;

    [self updateValueLabels:&p];
    self.suppressCallbacks = NO;
}

- (void)updateValueLabels:(const cvp_params_t *)p
{
    self.inputGainVal.stringValue = [NSString stringWithFormat:@"%+.1f dB", p->input_gain_db];
    self.hpfValLabel.stringValue = (p->hpf_hz < 1.0f) ? LSTR(@"關閉", @"Off") : [NSString stringWithFormat:@"%.0f Hz", p->hpf_hz];
    self.eqWarmthVal.stringValue = [NSString stringWithFormat:@"%+.1f dB", p->eq_warmth_db];
    self.eqMudVal.stringValue = [NSString stringWithFormat:@"%+.1f dB", p->eq_mud_db];
    self.eqPresenceVal.stringValue = [NSString stringWithFormat:@"%+.1f dB", p->eq_presence_db];

    self.denoiseMixLabel.stringValue = [NSString stringWithFormat:@"%.0f%%", p->denoise_mix * 100.0f];
    self.gateValLabel.stringValue = [NSString stringWithFormat:@"%.0f dBFS", p->gate_threshold_db];
    self.deesserVal.stringValue = [NSString stringWithFormat:@"%.0f%%", p->deesser_amount * 100.0f];

    self.agcTargetLabel.stringValue = [NSString stringWithFormat:@"%.1f LUFS", p->agc_target_db];
    self.agcBoostLabel.stringValue = [NSString stringWithFormat:@"+%.1f dB", p->agc_max_boost_db];
    self.agcCutLabel.stringValue = [NSString stringWithFormat:@"-%.1f dB", p->agc_max_cut_db];
    self.agcGateLabel.stringValue = [NSString stringWithFormat:@"%.0f dBFS", p->agc_gate_db];
    self.limCeilingLabel.stringValue = [NSString stringWithFormat:@"%.1f dBTP", p->limiter_ceiling_db];
    self.limReleaseLabel.stringValue = [NSString stringWithFormat:@"%.0f ms", p->limiter_release_ms];

    self.qDenoiseVal.stringValue = [NSString stringWithFormat:@"%.0f%%", p->denoise_enabled ? p->denoise_mix * 100.0f : 0.0f];
    self.qTargetVal.stringValue = [NSString stringWithFormat:@"%.1f LUFS", p->agc_target_db];
    self.qCeilingVal.stringValue = [NSString stringWithFormat:@"%.1f dBTP", p->limiter_ceiling_db];
}

- (void)applyAndPersistParams:(const cvp_params_t *)p
{
    if (self.activeABSlot == 0) self.slotAParams = *p;
    else self.slotBParams = *p;
    cvp_bridge_apply_params(self.selectedInstanceID, p);
    [self syncControlsFromEngine];
}

- (void)onModeChanged:(id)sender
{
    (void)sender;
    [self applyUIMode:(self.modeSegment.selectedSegment == 1)];
}

- (void)onABChanged:(id)sender
{
    (void)sender;
    if (self.selectedInstanceID == 0) {
        self.abSegment.selectedSegment = self.activeABSlot;
        return;
    }
    NSInteger nextSlot = self.abSegment.selectedSegment;
    if (nextSlot == self.activeABSlot) return;

    cvp_params_t cur;
    if (!cvp_bridge_get_params(self.selectedInstanceID, &cur)) cvp_params_default(&cur);
    if (self.activeABSlot == 0) {
        self.slotAParams = cur;
        if (!self.slotBInitialized) {
            self.slotBParams = cur;
            self.slotBInitialized = YES;
        }
        self.activeABSlot = 1;
        cvp_bridge_apply_params(self.selectedInstanceID, &_slotBParams);
    } else {
        self.slotBParams = cur;
        self.activeABSlot = 0;
        cvp_bridge_apply_params(self.selectedInstanceID, &_slotAParams);
    }
    [self syncControlsFromEngine];
}

- (void)onInstanceChanged:(id)sender
{
    (void)sender;
    self.selectedInstanceID = (uint64_t)self.instancePopup.selectedItem.tag;
    [self syncControlsFromEngine];
}

- (void)onAttachSource:(id)sender
{
    NSMenuItem *item = [sender selectedItem];
    NSString *srcName = item.representedObject;
    if (srcName.length > 0) {
        uint64_t newID = cvp_bridge_attach_to_source([srcName UTF8String]);
        [self reloadInstancesSelecting:newID];
    }
}

- (void)onAttachDuck:(id)sender
{
    NSMenuItem *item = [sender selectedItem];
    NSString *srcName = item.representedObject;
    if (srcName.length > 0) {
        cvp_bridge_attach_duck_to_source([srcName UTF8String], -8.0f);
        [self reloadInstancesSelecting:self.selectedInstanceID];
    }
}

- (void)onRefreshSources:(id)sender
{
    (void)sender;
    [self reloadInstancesSelecting:self.selectedInstanceID];
}

- (void)onPinToggle:(id)sender
{
    (void)sender;
    self.pinnedOnTop = (self.pinCheck.state == NSControlStateValueOn);
    self.window.level = self.pinnedOnTop ? NSFloatingWindowLevel : NSNormalWindowLevel;
}

- (void)onPresetChanged:(id)sender
{
    (void)sender;
    if (self.suppressCallbacks || self.selectedInstanceID == 0) return;
    NSInteger idx = self.presetPopup.indexOfSelectedItem;
    cvp_bridge_apply_preset(self.selectedInstanceID, (int)idx);
    [self syncControlsFromEngine];
}

- (void)onQuickPresetBtn:(id)sender
{
    if (self.selectedInstanceID == 0) return;
    NSInteger idx = [(NSButton *)sender tag];
    [self.presetPopup selectItemAtIndex:idx];
    cvp_bridge_apply_preset(self.selectedInstanceID, (int)idx);
    [self syncControlsFromEngine];
}

- (void)onSaveUserPreset:(id)sender
{
    (void)sender;
    if (self.selectedInstanceID == 0) return;
    cvp_params_t p;
    if (!cvp_bridge_get_params(self.selectedInstanceID, &p)) return;

    NSURL *url = [self appSupportFile:@"user_presets.json"];
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSData *existing = [NSData dataWithContentsOfURL:url];
    if (existing) {
        id parsed = [NSJSONSerialization JSONObjectWithData:existing options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) [all addEntriesFromDictionary:parsed];
    }
    NSString *slotKey = [NSString stringWithFormat:@"slot_%ld", (long)self.userSlotPopup.indexOfSelectedItem + 1];
    all[slotKey] = @{
        @"input_mode": @(p.input_mode),
        @"input_gain_db": @(p.input_gain_db),
        @"hpf_hz": @(p.hpf_hz),
        @"eq_warmth_db": @(p.eq_warmth_db),
        @"eq_mud_db": @(p.eq_mud_db),
        @"eq_presence_db": @(p.eq_presence_db),
        @"denoise_enabled": @(p.denoise_enabled),
        @"ai_engine": @(p.ai_engine),
        @"denoise_mix": @(p.denoise_mix),
        @"gate_enabled": @(p.gate_enabled),
        @"gate_threshold_db": @(p.gate_threshold_db),
        @"deesser_enabled": @(p.deesser_enabled),
        @"deesser_amount": @(p.deesser_amount),
        @"agc_enabled": @(p.agc_enabled),
        @"agc_target_db": @(p.agc_target_db),
        @"agc_max_boost_db": @(p.agc_max_boost_db),
        @"agc_max_cut_db": @(p.agc_max_cut_db),
        @"agc_gate_db": @(p.agc_gate_db),
        @"agc_speed": @(p.agc_speed),
        @"limiter_enabled": @(p.limiter_enabled),
        @"limiter_ceiling_db": @(p.limiter_ceiling_db),
        @"limiter_release_ms": @(p.limiter_release_ms),
    };
    NSData *outData = [NSJSONSerialization dataWithJSONObject:all options:NSJSONWritingPrettyPrinted error:nil];
    [outData writeToURL:url atomically:YES];
}

- (void)onLoadUserPreset:(id)sender
{
    (void)sender;
    if (self.selectedInstanceID == 0) return;
    NSData *data = [NSData dataWithContentsOfURL:[self appSupportFile:@"user_presets.json"]];
    if (!data) return;
    NSDictionary *all = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![all isKindOfClass:[NSDictionary class]]) return;
    NSString *slotKey = [NSString stringWithFormat:@"slot_%ld", (long)self.userSlotPopup.indexOfSelectedItem + 1];
    NSDictionary *d = all[slotKey];
    if (![d isKindOfClass:[NSDictionary class]]) return;

    cvp_params_t p;
    cvp_params_default(&p);
    if (d[@"input_mode"]) p.input_mode = [d[@"input_mode"] intValue];
    if (d[@"input_gain_db"]) p.input_gain_db = [d[@"input_gain_db"] floatValue];
    if (d[@"hpf_hz"]) p.hpf_hz = [d[@"hpf_hz"] floatValue];
    if (d[@"eq_warmth_db"]) p.eq_warmth_db = [d[@"eq_warmth_db"] floatValue];
    if (d[@"eq_mud_db"]) p.eq_mud_db = [d[@"eq_mud_db"] floatValue];
    if (d[@"eq_presence_db"]) p.eq_presence_db = [d[@"eq_presence_db"] floatValue];
    if (d[@"denoise_enabled"]) p.denoise_enabled = [d[@"denoise_enabled"] boolValue];
    if (d[@"ai_engine"]) p.ai_engine = [d[@"ai_engine"] intValue];
    if (d[@"denoise_mix"]) p.denoise_mix = [d[@"denoise_mix"] floatValue];
    if (d[@"gate_enabled"]) p.gate_enabled = [d[@"gate_enabled"] boolValue];
    if (d[@"gate_threshold_db"]) p.gate_threshold_db = [d[@"gate_threshold_db"] floatValue];
    if (d[@"deesser_enabled"]) p.deesser_enabled = [d[@"deesser_enabled"] boolValue];
    if (d[@"deesser_amount"]) p.deesser_amount = [d[@"deesser_amount"] floatValue];
    if (d[@"agc_enabled"]) p.agc_enabled = [d[@"agc_enabled"] boolValue];
    if (d[@"agc_target_db"]) p.agc_target_db = [d[@"agc_target_db"] floatValue];
    if (d[@"agc_max_boost_db"]) p.agc_max_boost_db = [d[@"agc_max_boost_db"] floatValue];
    if (d[@"agc_max_cut_db"]) p.agc_max_cut_db = [d[@"agc_max_cut_db"] floatValue];
    if (d[@"agc_gate_db"]) p.agc_gate_db = [d[@"agc_gate_db"] floatValue];
    if (d[@"agc_speed"]) p.agc_speed = [d[@"agc_speed"] intValue];
    if (d[@"limiter_enabled"]) p.limiter_enabled = [d[@"limiter_enabled"] boolValue];
    if (d[@"limiter_ceiling_db"]) p.limiter_ceiling_db = [d[@"limiter_ceiling_db"] floatValue];
    if (d[@"limiter_release_ms"]) p.limiter_release_ms = [d[@"limiter_release_ms"] floatValue];
    [self applyAndPersistParams:&p];
}

- (void)onQuickParamChanged:(id)sender
{
    if (self.suppressCallbacks || self.selectedInstanceID == 0) return;

    cvp_params_t p;
    if (!cvp_bridge_get_params(self.selectedInstanceID, &p)) return;

    /* Only touch what this control owns, so Pro Rack tuning survives. */
    if (sender == self.qEngineSegment) {
        p.ai_engine = (int)self.qEngineSegment.selectedSegment;
        p.denoise_enabled = (p.denoise_mix > 0.01f);
    } else if (sender == self.qDenoiseSlider) {
        p.denoise_mix = (float)(round(self.qDenoiseSlider.doubleValue) / 100.0);
        p.denoise_enabled = (p.denoise_mix > 0.01f);
    } else if (sender == self.qTargetSlider) {
        p.agc_enabled = YES;
        p.agc_target_db = (float)(round(self.qTargetSlider.doubleValue * 2.0) / 2.0);
    } else if (sender == self.qCeilingSlider) {
        p.limiter_enabled = YES;
        p.limiter_ceiling_db = (float)(round(self.qCeilingSlider.doubleValue * 10.0) / 10.0);
    } else if (sender == self.qCh1MonoCheck) {
        p.input_mode = (self.qCh1MonoCheck.state == NSControlStateValueOn) ? CVP_INPUT_CH1_DUAL : CVP_INPUT_STEREO;
    } else if (sender == self.qCantoPolishCheck) {
        BOOL cantoOn = (self.qCantoPolishCheck.state == NSControlStateValueOn);
        p.deesser_enabled = cantoOn;
        if (cantoOn && p.eq_presence_db < 0.5f) {
            p.eq_warmth_db = 1.5f;
            p.eq_mud_db = -2.0f;
            p.eq_presence_db = 2.0f;
        } else if (!cantoOn) {
            p.eq_warmth_db = 0.0f;
            p.eq_mud_db = 0.0f;
            p.eq_presence_db = 0.0f;
        }
    }

    [self applyAndPersistParams:&p];
}

- (void)onProParamChanged:(id)sender
{
    (void)sender;
    if (self.suppressCallbacks || self.selectedInstanceID == 0) return;

    cvp_params_t p;
    cvp_params_default(&p);
    p.bypass = (self.bypassCheck.state == NSControlStateValueOn);
    p.input_mode = (int)self.inputModePopup.indexOfSelectedItem;
    p.input_gain_db = (float)(round(self.inputGainSlider.doubleValue * 2.0) / 2.0);
    p.hpf_hz = (float)round(self.hpfSlider.doubleValue / 5.0) * 5.0f;
    p.eq_warmth_db = (float)(round(self.eqWarmthSlider.doubleValue * 2.0) / 2.0);
    p.eq_mud_db = (float)(round(self.eqMudSlider.doubleValue * 2.0) / 2.0);
    p.eq_presence_db = (float)(round(self.eqPresenceSlider.doubleValue * 2.0) / 2.0);

    p.denoise_enabled = (self.denoiseCheck.state == NSControlStateValueOn);
    p.ai_engine = (int)self.aiEnginePopup.indexOfSelectedItem;
    p.denoise_mix = (float)(round(self.denoiseMixSlider.doubleValue) / 100.0);
    p.gate_enabled = (self.gateCheck.state == NSControlStateValueOn);
    p.gate_threshold_db = (float)round(self.gateSlider.doubleValue);

    p.deesser_enabled = (self.deesserCheck.state == NSControlStateValueOn);
    p.deesser_amount = (float)(round(self.deesserSlider.doubleValue) / 100.0);

    p.agc_enabled = (self.agcCheck.state == NSControlStateValueOn);
    p.agc_target_db = (float)(round(self.agcTargetSlider.doubleValue * 2.0) / 2.0);
    p.agc_max_boost_db = (float)(round(self.agcBoostSlider.doubleValue * 2.0) / 2.0);
    p.agc_max_cut_db = (float)(round(self.agcCutSlider.doubleValue * 2.0) / 2.0);
    p.agc_gate_db = (float)round(self.agcGateSlider.doubleValue);
    p.agc_speed = (int)self.agcSpeedPopup.indexOfSelectedItem;

    p.limiter_enabled = (self.limCheck.state == NSControlStateValueOn);
    p.limiter_ceiling_db = (float)(round(self.limCeilingSlider.doubleValue * 10.0) / 10.0);
    p.limiter_release_ms = (float)(round(self.limReleaseSlider.doubleValue / 5.0) * 5.0);

    [self applyAndPersistParams:&p];
}

- (void)windowWillClose:(NSNotification *)notification
{
    (void)notification;
    [self stopMeterTimer];
}

@end

/* -------------------------------------------------------------------------- */
/* C Bridge Entry Points                                                      */
/* -------------------------------------------------------------------------- */

extern "C" void cvp_panel_show(uint64_t preferred_inst_id)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_panel) {
            g_panel = [[CVPPanelController alloc] init];
        }
        [g_panel reloadInstancesSelecting:preferred_inst_id];
        [g_panel showWindow:nil];
        [g_panel.window makeKeyAndOrderFront:nil];
        [g_panel startMeterTimer];
    });
}

extern "C" void cvp_panel_refresh(uint64_t changed_inst_id)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_panel || !g_panel.window.isVisible)
            return;
        if (changed_inst_id == 0 || changed_inst_id != g_panel.selectedInstanceID) {
            [g_panel reloadInstancesSelecting:g_panel.selectedInstanceID];
        } else {
            [g_panel syncControlsFromEngine];
        }
    });
}

extern "C" void cvp_panel_shutdown(void)
{
    if ([NSThread isMainThread]) {
        if (g_panel) {
            [g_panel stopMeterTimer];
            [g_panel close];
            g_panel = nil;
        }
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            if (g_panel) {
                [g_panel stopMeterTimer];
                [g_panel close];
                g_panel = nil;
            }
        });
    }
}
