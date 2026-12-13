// Flyvi — Home-button gestures, status-bar battery temperature, auto Low Power Mode.
// Target: iOS 15.x, arm64, rootless (Dopamine). Loaded into SpringBoard and UIKit apps.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <math.h>

// ---------------------------------------------------------------- constants

#define FLV_DOMAIN        @"com.flyvi.tweak"
#define FLV_PREFS_NOTIFY  "com.flyvi.tweak/prefsChanged"
#define FLV_RESPRING_NOTE "com.flyvi.tweak/respring"
#define FLV_TEMP_STATE    "com.flyvi.tweak.battery-temp"

static NSString *const kEnabled        = @"enabled";
static NSString *const kHaptic         = @"haptic";
static NSString *const kGestureTriple  = @"gestureTriple";
static NSString *const kGestureLong    = @"gestureLong";
static NSString *const kGestureDouble  = @"gestureDouble";
static NSString *const kBundleTriple   = @"bundleTriple";
static NSString *const kBundleLong     = @"bundleLong";
static NSString *const kBundleDouble   = @"bundleDouble";
static NSString *const kTempEnabled    = @"tempEnabled";
static NSString *const kTempPlacement  = @"tempPlacement";   // 0 = next to battery %, 1 = next to clock
static NSString *const kTempFahrenheit = @"tempFahrenheit";
static NSString *const kTempShowUnit   = @"tempShowUnit";
static NSString *const kTempDecimal    = @"tempDecimal";
static NSString *const kLPMEnabled     = @"lpmEnabled";
static NSString *const kLPMThreshold   = @"lpmThreshold";
static NSString *const kLPMOffOnCharge = @"lpmOffOnCharge";

// ---------------------------------------------------------------- IOKit (private, declared by hand)

typedef mach_port_t io_object_t;
typedef io_object_t io_service_t;
extern CFMutableDictionaryRef IOServiceMatching(const char *name);
extern io_service_t IOServiceGetMatchingService(mach_port_t mainPort, CFDictionaryRef matching);
extern CFTypeRef IORegistryEntryCreateCFProperty(io_service_t entry, CFStringRef key, CFAllocatorRef allocator, uint32_t options);
extern kern_return_t IOObjectRelease(io_object_t object);

// ---------------------------------------------------------------- minimal private interfaces

@interface SBHomeHardwareButtonActions : NSObject
- (void)performTriplePressUpActions;
- (void)performLongPressActions;
- (void)performDoublePressDownActions;
@end

@interface SBHomeHardwareButton : NSObject
- (long long)maximumPressCount;
- (void)setMaximumPressCount:(long long)count;
@end

@interface SpringBoard : UIApplication
- (void)applicationDidFinishLaunching:(id)application;
@end

@interface _UIStatusBarStringView : UILabel
- (void)setText:(NSString *)text;
@end

// ---------------------------------------------------------------- preferences

static NSUserDefaults *FLVDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:FLV_DOMAIN];
    });
    return defaults;
}

static BOOL FLVBool(NSString *key, BOOL fallback) {
    id value = [FLVDefaults() objectForKey:key];
    return value ? [value boolValue] : fallback;
}

static NSInteger FLVInt(NSString *key, NSInteger fallback) {
    id value = [FLVDefaults() objectForKey:key];
    return value ? [value integerValue] : fallback;
}

static NSString *FLVString(NSString *key, NSString *fallback) {
    id value = [FLVDefaults() objectForKey:key];
    return [value isKindOfClass:[NSString class]] ? value : fallback;
}

static BOOL FLVMasterEnabled(void) {
    return FLVBool(kEnabled, YES);
}

// ---------------------------------------------------------------- battery temperature

static int gTempToken = -1;

// Reads the battery temperature (°C) straight from the battery driver. SpringBoard only.
static double FLVReadBatteryTempFromIOKit(void) {
    double result = NAN;
    io_service_t service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSmartBattery"));
    if (service) {
        CFTypeRef raw = IORegistryEntryCreateCFProperty(service, CFSTR("Temperature"), kCFAllocatorDefault, 0);
        if (raw) {
            if (CFGetTypeID(raw) == CFNumberGetTypeID()) {
                SInt64 centi = 0;
                if (CFNumberGetValue((CFNumberRef)raw, kCFNumberSInt64Type, &centi)) {
                    result = (double)centi / 100.0;
                }
            }
            CFRelease(raw);
        }
        IOObjectRelease(service);
    }
    return result;
}

// SpringBoard publishes the value through notifyd state, so sandboxed apps can read it as well.
static void FLVPublishTemperature(void) {
    if (gTempToken == -1 && notify_register_check(FLV_TEMP_STATE, &gTempToken) != NOTIFY_STATUS_OK) {
        gTempToken = -1;
        return;
    }
    double celsius = FLVReadBatteryTempFromIOKit();
    uint64_t state = 0;
    if (!isnan(celsius)) {
        state = (uint64_t)llround(celsius * 100.0) + 100000ULL; // offset keeps negative values representable; 0 = unknown
    }
    notify_set_state(gTempToken, state);
}

static double FLVReadPublishedTemperature(void) {
    if (gTempToken == -1 && notify_register_check(FLV_TEMP_STATE, &gTempToken) != NOTIFY_STATUS_OK) {
        gTempToken = -1;
        return NAN;
    }
    uint64_t state = 0;
    if (notify_get_state(gTempToken, &state) != NOTIFY_STATUS_OK || state == 0) {
        return NAN;
    }
    return ((double)((int64_t)state - 100000)) / 100.0;
}

static NSString *FLVFormatTemperature(double celsius) {
    BOOL fahrenheit = FLVBool(kTempFahrenheit, NO);
    BOOL decimal = FLVBool(kTempDecimal, YES);
    BOOL unit = FLVBool(kTempShowUnit, YES);
    double value = fahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius;
    NSString *number = decimal ? [NSString stringWithFormat:@"%.1f", value]
                               : [NSString stringWithFormat:@"%.0f", value];
    NSString *suffix = unit ? (fahrenheit ? @"°F" : @"°C") : @"°";
    return [number stringByAppendingString:suffix];
}

// ---------------------------------------------------------------- status bar string tracking

typedef NS_ENUM(NSInteger, FLVStringKind) {
    FLVStringKindOther = 0,
    FLVStringKindPercent = 1,
    FLVStringKindClock = 2,
};

static const void *kBaseTextKey = &kBaseTextKey;
static NSHashTable *gTrackedViews;
static NSTimer *gRefreshTimer;

static BOOL FLVIsSpace(unichar c) {
    return c == ' ' || c == 0x00A0 || c == 0x202F || c == 0x2009;
}

// "87%", "87 %" (NBSP in uk/ru locales) -> percent. "23:15", "11:15 PM" -> clock.
static FLVStringKind FLVClassifyString(NSString *text) {
    NSUInteger length = text.length;
    if (length < 2 || length > 12) return FLVStringKindOther;

    unichar last = [text characterAtIndex:length - 1];
    if (last == '%') {
        NSUInteger digits = 0;
        for (NSUInteger i = 0; i < length - 1; i++) {
            unichar c = [text characterAtIndex:i];
            if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:c]) digits++;
            else if (!FLVIsSpace(c)) return FLVStringKindOther;
        }
        return (digits >= 1 && digits <= 3) ? FLVStringKindPercent : FLVStringKindOther;
    }

    BOOL hasSeparator = NO;
    NSUInteger digitCount = 0;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == ':' || c == '.') { hasSeparator = YES; continue; }
        if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:c]) { digitCount++; continue; }
        if (FLVIsSpace(c) || [[NSCharacterSet letterCharacterSet] characterIsMember:c]) continue;
        return FLVStringKindOther;
    }
    unichar first = [text characterAtIndex:0];
    if (hasSeparator && digitCount >= 3 && digitCount <= 4 &&
        [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:first] &&
        [text rangeOfString:@":"].location != NSNotFound) {
        return FLVStringKindClock;
    }
    return FLVStringKindOther;
}

static NSString *FLVCompose(NSString *base, FLVStringKind kind) {
    if (!FLVMasterEnabled() || !FLVBool(kTempEnabled, YES)) return base;
    NSInteger placement = FLVInt(kTempPlacement, 0);
    if (placement == 0 && kind != FLVStringKindPercent) return base;
    if (placement == 1 && kind != FLVStringKindClock) return base;
    double celsius = FLVReadPublishedTemperature();
    if (isnan(celsius)) return base;
    return [NSString stringWithFormat:@"%@ · %@", base, FLVFormatTemperature(celsius)];
}

static void FLVRefreshTrackedViews(void) {
    if (!gTrackedViews) return;
    for (UILabel *view in [gTrackedViews allObjects]) {
        NSString *base = objc_getAssociatedObject(view, kBaseTextKey);
        if (!base || !view.window) continue;
        [(_UIStatusBarStringView *)view setText:base]; // goes through our hook and is recomposed
    }
}

static void FLVEnsureRefreshTimer(void) {
    if (gRefreshTimer) return;
    gRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:10.0 repeats:YES block:^(NSTimer *timer) {
        FLVRefreshTrackedViews();
    }];
    gRefreshTimer.tolerance = 3.0;
}

// ---------------------------------------------------------------- Low Power Mode

static BOOL FLVSetLowPowerMode(BOOL enabled) {
    dlopen("/System/Library/PrivateFrameworks/CoreDuet.framework/CoreDuet", RTLD_LAZY);
    long long mode = enabled ? 1 : 0;

    Class saverClass = NSClassFromString(@"_CDBatterySaver");
    if (saverClass) {
        id saver = nil;
        if ([saverClass respondsToSelector:NSSelectorFromString(@"batterySaver")]) {
            saver = ((id (*)(Class, SEL))objc_msgSend)(saverClass, NSSelectorFromString(@"batterySaver"));
        } else if ([saverClass respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
            saver = ((id (*)(Class, SEL))objc_msgSend)(saverClass, NSSelectorFromString(@"sharedInstance"));
        }
        if (saver) {
            SEL withError = NSSelectorFromString(@"setPowerMode:error:");
            SEL fromSource = NSSelectorFromString(@"setPowerMode:fromSource:");
            SEL plain = NSSelectorFromString(@"setMode:");
            if ([saver respondsToSelector:withError]) {
                NSError *error = nil;
                return ((BOOL (*)(id, SEL, long long, NSError **))objc_msgSend)(saver, withError, mode, &error);
            }
            if ([saver respondsToSelector:fromSource]) {
                return ((BOOL (*)(id, SEL, long long, id))objc_msgSend)(saver, fromSource, mode, @"SpringBoard");
            }
            if ([saver respondsToSelector:plain]) {
                ((long long (*)(id, SEL, long long))objc_msgSend)(saver, plain, mode);
                return YES;
            }
        }
    }

    Class pmClass = NSClassFromString(@"_PMLowPowerMode");
    if (pmClass && [pmClass respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id pm = ((id (*)(Class, SEL))objc_msgSend)(pmClass, NSSelectorFromString(@"sharedInstance"));
        SEL setter = NSSelectorFromString(@"setPowerMode:fromSource:");
        if (pm && [pm respondsToSelector:setter]) {
            ((void (*)(id, SEL, long long, id))objc_msgSend)(pm, setter, mode, @"SpringBoard");
            return YES;
        }
    }
    return NO;
}

static BOOL gLPMEngaged = NO;   // already triggered during this discharge cycle
static BOOL gLPMEnabledByUs = NO;

static void FLVEvaluateAutoLowPower(void) {
    if (!FLVMasterEnabled() || !FLVBool(kLPMEnabled, YES)) return;

    UIDevice *device = [UIDevice currentDevice];
    if (!device.batteryMonitoringEnabled) device.batteryMonitoringEnabled = YES;

    float level = device.batteryLevel;
    if (level < 0.0f) return; // unknown yet
    NSInteger percent = (NSInteger)lroundf(level * 100.0f);
    UIDeviceBatteryState state = device.batteryState;
    BOOL plugged = (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull);
    BOOL lowPowerOn = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    NSInteger threshold = FLVInt(kLPMThreshold, 30);

    if (plugged) {
        if (gLPMEnabledByUs && lowPowerOn && FLVBool(kLPMOffOnCharge, YES)) {
            FLVSetLowPowerMode(NO);
        }
        gLPMEnabledByUs = NO;
        gLPMEngaged = NO;
        return;
    }

    if (percent > threshold + 5) { // hysteresis: re-arm after the level recovered
        gLPMEngaged = NO;
        return;
    }

    if (percent <= threshold && !gLPMEngaged) {
        gLPMEngaged = YES; // only once per cycle, so a manual switch-off by the user is respected
        if (!lowPowerOn && FLVSetLowPowerMode(YES)) {
            gLPMEnabledByUs = YES;
        }
    }
}

// ---------------------------------------------------------------- actions

static AVCaptureDevice *gTorchDevice;

static void FLVToggleFlashlight(void) {
    if (!gTorchDevice) gTorchDevice = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    AVCaptureDevice *device = gTorchDevice;
    if (!device || !device.hasTorch) return;
    NSError *error = nil;
    if (![device lockForConfiguration:&error]) return;
    if (device.torchMode == AVCaptureTorchModeOn) {
        device.torchMode = AVCaptureTorchModeOff;
    } else {
        [device setTorchModeOnWithLevel:1.0f error:&error];
    }
    [device unlockForConfiguration];
}

static void FLVTakeScreenshot(void) {
    UIApplication *app = [UIApplication sharedApplication];
    SEL managerSel = NSSelectorFromString(@"screenshotManager");
    if (![app respondsToSelector:managerSel]) return;
    id manager = ((id (*)(id, SEL))objc_msgSend)(app, managerSel);
    SEL saveSel = NSSelectorFromString(@"saveScreenshots");
    if (manager && [manager respondsToSelector:saveSel]) {
        ((void (*)(id, SEL))objc_msgSend)(manager, saveSel);
    }
}

static void FLVLockDevice(void) {
    UIApplication *app = [UIApplication sharedApplication];
    SEL lockSel = NSSelectorFromString(@"_simulateLockButtonPress");
    if ([app respondsToSelector:lockSel]) {
        ((void (*)(id, SEL))objc_msgSend)(app, lockSel);
    }
}

static void FLVRespring(void) {
    Class actionClass = NSClassFromString(@"SBSRelaunchAction");
    Class serviceClass = NSClassFromString(@"FBSSystemService");
    SEL actionSel = NSSelectorFromString(@"actionWithReason:options:targetURL:");
    if (actionClass && serviceClass && [actionClass respondsToSelector:actionSel]) {
        id action = ((id (*)(Class, SEL, id, unsigned long long, id))objc_msgSend)(actionClass, actionSel, @"Flyvi", 4ULL /* fade to black */, nil);
        id service = ((id (*)(Class, SEL))objc_msgSend)(serviceClass, NSSelectorFromString(@"sharedService"));
        SEL sendSel = NSSelectorFromString(@"sendActions:withResult:");
        if (action && service && [service respondsToSelector:sendSel]) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(service, sendSel, [NSSet setWithObject:action], nil);
            return;
        }
    }
    exit(0); // launchd restarts SpringBoard
}

static void FLVToggleLowPowerMode(void) {
    BOOL on = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    FLVSetLowPowerMode(!on);
}

static void FLVOpenApplication(NSString *bundleID) {
    if (bundleID.length == 0) return;
    UIApplication *app = [UIApplication sharedApplication];
    SEL launchSel = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
    if ([app respondsToSelector:launchSel]) {
        ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)(app, launchSel, bundleID, NO);
        return;
    }
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (workspaceClass) {
        id workspace = ((id (*)(Class, SEL))objc_msgSend)(workspaceClass, NSSelectorFromString(@"defaultWorkspace"));
        SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
        if (workspace && [workspace respondsToSelector:openSel]) {
            ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bundleID);
        }
    }
}

// Returns YES when Flyvi handled the gesture (so the stock action must be skipped).
static BOOL FLVHandleGesture(NSString *actionKey, NSString *bundleKey, NSString *fallbackAction) {
    if (!FLVMasterEnabled()) return NO;
    NSString *action = FLVString(actionKey, fallbackAction);
    if (action.length == 0 || [action isEqualToString:@"default"]) return NO;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (FLVBool(kHaptic, YES)) AudioServicesPlaySystemSound(1519);
        if ([action isEqualToString:@"flashlight"])        FLVToggleFlashlight();
        else if ([action isEqualToString:@"screenshot"])   FLVTakeScreenshot();
        else if ([action isEqualToString:@"lock"])         FLVLockDevice();
        else if ([action isEqualToString:@"respring"])     FLVRespring();
        else if ([action isEqualToString:@"lowpower"])     FLVToggleLowPowerMode();
        else if ([action isEqualToString:@"app"])          FLVOpenApplication(FLVString(bundleKey, @""));
    });
    return YES;
}

static BOOL FLVGestureIsCustom(NSString *actionKey, NSString *fallbackAction) {
    if (!FLVMasterEnabled()) return NO;
    NSString *action = FLVString(actionKey, fallbackAction);
    return action.length > 0 && ![action isEqualToString:@"default"];
}

// ---------------------------------------------------------------- notifications

static void FLVPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [FLVDefaults() synchronize];
        FLVRefreshTrackedViews();
        if ([[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.springboard"]) {
            FLVPublishTemperature();
            FLVEvaluateAutoLowPower();
            FLVRefreshTrackedViews();
        }
    });
}

static void FLVRespringRequested(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{ FLVRespring(); });
}

// ---------------------------------------------------------------- SpringBoard group

%group FlyviSpringBoard

%hook SBHomeHardwareButtonActions

- (void)performTriplePressUpActions {
    if (!FLVHandleGesture(kGestureTriple, kBundleTriple, @"flashlight")) %orig;
}

- (void)performLongPressActions {
    if (!FLVHandleGesture(kGestureLong, kBundleLong, @"default")) %orig;
}

- (void)performDoublePressDownActions {
    if (!FLVHandleGesture(kGestureDouble, kBundleDouble, @"default")) %orig;
}

%end

%hook SBHomeHardwareButton

// Triple press is only recognised when the button allows at least 3 presses.
- (long long)maximumPressCount {
    long long count = %orig;
    if (count < 3 && FLVGestureIsCustom(kGestureTriple, @"flashlight")) return 3;
    return count;
}

- (void)setMaximumPressCount:(long long)count {
    if (count < 3 && FLVGestureIsCustom(kGestureTriple, @"flashlight")) count = 3;
    %orig(count);
}

%end

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;

    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    FLVPublishTemperature();
    [NSTimer scheduledTimerWithTimeInterval:10.0 repeats:YES block:^(NSTimer *timer) {
        FLVPublishTemperature();
    }];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    void (^reevaluate)(NSNotification *) = ^(NSNotification *note) { FLVEvaluateAutoLowPower(); };
    [center addObserverForName:UIDeviceBatteryLevelDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:reevaluate];
    [center addObserverForName:UIDeviceBatteryStateDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:reevaluate];
    [NSTimer scheduledTimerWithTimeInterval:60.0 repeats:YES block:^(NSTimer *timer) {
        FLVEvaluateAutoLowPower();
    }];

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, FLVRespringRequested,
                                    CFSTR(FLV_RESPRING_NOTE), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        FLVEvaluateAutoLowPower();
    });
}

%end

%end // FlyviSpringBoard

// ---------------------------------------------------------------- status bar group (SpringBoard + apps)

%group FlyviStatusBar

%hook _UIStatusBarStringView

- (void)setText:(NSString *)text {
    if (![text isKindOfClass:[NSString class]]) {
        %orig;
        return;
    }
    FLVStringKind kind = FLVClassifyString(text);
    if (kind == FLVStringKindOther) {
        %orig;
        return;
    }

    objc_setAssociatedObject(self, kBaseTextKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!gTrackedViews) gTrackedViews = [NSHashTable weakObjectsHashTable];
    [gTrackedViews addObject:self];
    FLVEnsureRefreshTimer();

    %orig(FLVCompose(text, kind));
}

%end

%end // FlyviStatusBar

// ---------------------------------------------------------------- entry point

%ctor {
    @autoreleasepool {
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
        if (bundleID.length == 0 || [bundlePath hasSuffix:@".appex"]) return;

        BOOL isSpringBoard = [bundleID isEqualToString:@"com.apple.springboard"];

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, FLVPrefsChanged,
                                        CFSTR(FLV_PREFS_NOTIFY), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

        if (isSpringBoard) {
            %init(FlyviSpringBoard);
        }
        if (NSClassFromString(@"_UIStatusBarStringView")) {
            %init(FlyviStatusBar);
        }
    }
}
