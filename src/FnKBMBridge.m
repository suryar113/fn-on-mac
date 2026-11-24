#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>

static uint8_t *gDirectActive = NULL;
static uint8_t *gMouseLocked = NULL;
static uint8_t *gControllerMode = NULL;
static __unsafe_unretained id *gCapturedMouseInputPtr = NULL;
static __unsafe_unretained id *gOriginalMouseHandlerPtr = NULL;
static IMP gRealSetMouseMovedHandler = NULL;
static BOOL gUnwrappedMouseMoved = NO;

static dispatch_source_t gTimer = NULL;

// Runtime-inspectable/modifiable controls — ALWAYS defaults to UNLOCKED (0)
uint8_t gFnPointerLock = 0;
uint8_t gFnAlwaysPreserveIndirectTouch = 0;
static uint8_t gGameWantsLock = 0;
static BOOL gGameUIReady = NO;
float gFnMouseScale = 1.0f;
static id sMoveWrapBlock = nil;
static CFMutableSetRef sInputWraps = NULL;

// Saved originals
static void (*gOrigSetFixedScale)(id, SEL, double) = NULL;
static double (*gOrigGetScale)(id, SEL) = NULL;
static BOOL (*gOrigPrefersPointerLocked)(id, SEL) = NULL;
static NSInteger (*gOrigUITouchType)(id, SEL) = NULL;
static IMP gRealUITouchType = NULL;

static BOOL (*gOrigSetCategoryModeOpts)(id, SEL, NSString *, NSString *, NSUInteger, NSError **) = NULL;
static BOOL (*gOrigSetCategoryOpts)(id, SEL, NSString *, NSUInteger, NSError **) = NULL;
static BOOL (*gOrigSetCategory)(id, SEL, NSString *, NSError **) = NULL;

static NSInteger (*gOrigSceneOrientation)(id, SEL) = NULL;
static NSInteger (*gOrigGeomOrientation)(id, SEL) = NULL;
static NSInteger (*gOrigAppOrientation)(id, SEL) = NULL;
static NSInteger (*gOrigDeviceOrientation)(id, SEL) = NULL;
static NSInteger (*gOrigVCPreferredOrientation)(id, SEL) = NULL;
static NSUInteger (*gOrigVCSupportedOrientations)(id, SEL) = NULL;

typedef int (*CGAssociateFn)(boolean_t connected);
static CGAssociateFn gCGAssociate = NULL;

// --- 1. AVAudioSession deadlock fix (macOS 27 PlayAndRecord aggregate hang) ---
static NSString *SanitizeAudioCategory(NSString *cat) {
    if (cat && [cat isEqualToString:@"AVAudioSessionCategoryPlayAndRecord"]) {
        return @"AVAudioSessionCategoryPlayback";
    }
    return cat;
}

static BOOL HookSetCategoryModeOpts(id self, SEL _cmd, NSString *cat, NSString *mode, NSUInteger opts, NSError **err) {
    NSString *sc = SanitizeAudioCategory(cat);
    if (sc != cat) opts = 1;
    return gOrigSetCategoryModeOpts ? gOrigSetCategoryModeOpts(self, _cmd, sc, mode, opts, err) : YES;
}

static BOOL HookSetCategoryOpts(id self, SEL _cmd, NSString *cat, NSUInteger opts, NSError **err) {
    NSString *sc = SanitizeAudioCategory(cat);
    if (sc != cat) opts = 1;
    return gOrigSetCategoryOpts ? gOrigSetCategoryOpts(self, _cmd, sc, opts, err) : YES;
}

static BOOL HookSetCategory(id self, SEL _cmd, NSString *cat, NSError **err) {
    return gOrigSetCategory ? gOrigSetCategory(self, _cmd, SanitizeAudioCategory(cat), err) : YES;
}

static void InstallAudioSessionHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"AVAudioSession");
    if (!cls) return;
    installed = YES;
    Method m1 = class_getInstanceMethod(cls, sel_registerName("setCategory:mode:options:error:"));
    if (m1) {
        gOrigSetCategoryModeOpts = (BOOL (*)(id, SEL, NSString *, NSString *, NSUInteger, NSError **))method_getImplementation(m1);
        method_setImplementation(m1, (IMP)HookSetCategoryModeOpts);
    }
    Method m2 = class_getInstanceMethod(cls, sel_registerName("setCategory:withOptions:error:"));
    if (m2) {
        gOrigSetCategoryOpts = (BOOL (*)(id, SEL, NSString *, NSUInteger, NSError **))method_getImplementation(m2);
        method_setImplementation(m2, (IMP)HookSetCategoryOpts);
    }
    Method m3 = class_getInstanceMethod(cls, sel_registerName("setCategory:error:"));
    if (m3) {
        gOrigSetCategory = (BOOL (*)(id, SEL, NSString *, NSError **))method_getImplementation(m3);
        method_setImplementation(m3, (IMP)HookSetCategory);
    }
    NSLog(@"[FnKBMBridge] hooked AVAudioSession (PlayAndRecord -> Playback)");
}

// --- 2. Display fixes: UINSSceneView 1.0 scale + Landscape orientation ---
static void HookSetFixedSceneToSceneViewScaleFactor(id self, SEL _cmd, double scale) {
    if (gOrigSetFixedScale) {
        gOrigSetFixedScale(self, _cmd, 1.0);
    }
}

static double HookSceneToSceneViewScaleFactor(id self, SEL _cmd) {
    return 1.0;
}

static NSInteger HookSceneOrientation(id self, SEL _cmd) { return 3; }
static NSInteger HookGeomOrientation(id self, SEL _cmd) { return 3; }
static NSInteger HookAppOrientation(id self, SEL _cmd) { return 3; }
static NSInteger HookDeviceOrientation(id self, SEL _cmd) { return 3; }
static NSInteger HookVCPreferredOrientation(id self, SEL _cmd) { return 3; }
static NSUInteger HookVCSupportedOrientations(id self, SEL _cmd) { return 24; }

static void InstallDisplaySwizzles(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;

    Class svCls = NSClassFromString(@"UINSSceneView");
    if (svCls) {
        Method mSet = class_getInstanceMethod(svCls, sel_registerName("setFixedSceneToSceneViewScaleFactor:"));
        if (mSet) {
            gOrigSetFixedScale = (void (*)(id, SEL, double))method_getImplementation(mSet);
            method_setImplementation(mSet, (IMP)HookSetFixedSceneToSceneViewScaleFactor);
        }
        Method mGet = class_getInstanceMethod(svCls, sel_registerName("sceneToSceneViewScaleFactor"));
        if (mGet) {
            gOrigGetScale = (double (*)(id, SEL))method_getImplementation(mGet);
            method_setImplementation(mGet, (IMP)HookSceneToSceneViewScaleFactor);
        }
    }

    Class wsCls = NSClassFromString(@"UIWindowScene");
    if (wsCls) {
        Method m = class_getInstanceMethod(wsCls, sel_registerName("interfaceOrientation"));
        if (m) {
            gOrigSceneOrientation = (NSInteger (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)HookSceneOrientation);
        }
    }
    Class wsgCls = NSClassFromString(@"UIWindowSceneGeometry");
    if (wsgCls) {
        Method m = class_getInstanceMethod(wsgCls, sel_registerName("interfaceOrientation"));
        if (m) {
            gOrigGeomOrientation = (NSInteger (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)HookGeomOrientation);
        }
    }
    Class appCls = NSClassFromString(@"UIApplication");
    if (appCls) {
        Method m = class_getInstanceMethod(appCls, sel_registerName("statusBarOrientation"));
        if (m) {
            gOrigAppOrientation = (NSInteger (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)HookAppOrientation);
        }
    }
    Class devCls = NSClassFromString(@"UIDevice");
    if (devCls) {
        Method m = class_getInstanceMethod(devCls, sel_registerName("orientation"));
        if (m) {
            gOrigDeviceOrientation = (NSInteger (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)HookDeviceOrientation);
        }
    }
    Class vcCls = NSClassFromString(@"IOSViewController");
    if (vcCls) {
        Method m1 = class_getInstanceMethod(vcCls, sel_registerName("preferredInterfaceOrientationForPresentation"));
        if (m1) {
            gOrigVCPreferredOrientation = (NSInteger (*)(id, SEL))method_getImplementation(m1);
            method_setImplementation(m1, (IMP)HookVCPreferredOrientation);
        }
        Method m2 = class_getInstanceMethod(vcCls, sel_registerName("supportedInterfaceOrientations"));
        if (m2) {
            gOrigVCSupportedOrientations = (NSUInteger (*)(id, SEL))method_getImplementation(m2);
            method_setImplementation(m2, (IMP)HookVCSupportedOrientations);
        }
    }
    NSLog(@"[FnKBMBridge] swizzled UINSSceneView scale=1.0 + landscape orientation");
}

static void FixSceneViewScaleRecursive(id view) {
    if (!view) return;
    Class sceneViewCls = NSClassFromString(@"UINSSceneView");
    if (sceneViewCls && [view isKindOfClass:sceneViewCls]) {
        double cur = ((double (*)(id, SEL))objc_msgSend)(view, sel_registerName("fixedSceneToSceneViewScaleFactor"));
        if (cur != 1.0) {
            if (gOrigSetFixedScale) {
                gOrigSetFixedScale(view, sel_registerName("setFixedSceneToSceneViewScaleFactor:"), 1.0);
            } else {
                ((void (*)(id, SEL, double))objc_msgSend)(view, sel_registerName("setFixedSceneToSceneViewScaleFactor:"), 1.0);
            }
            SEL updProps = sel_registerName("_updateUIKitSceneProperties");
            if ([view respondsToSelector:updProps]) {
                ((void (*)(id, SEL))objc_msgSend)(view, updProps);
            }
            SEL updZoom = sel_registerName("_updateZoomLayer");
            if ([view respondsToSelector:updZoom]) {
                ((void (*)(id, SEL))objc_msgSend)(view, updZoom);
            }
        }
    }
    SEL subviewsSel = sel_registerName("subviews");
    if ([view respondsToSelector:subviewsSel]) {
        NSArray *subs = ((id (*)(id, SEL))objc_msgSend)(view, subviewsSel);
        for (id sub in subs) {
            FixSceneViewScaleRecursive(sub);
        }
    }
}

static void FixAllSceneViews(void) {
    Class nsAppCls = NSClassFromString(@"NSApplication");
    if (!nsAppCls) return;
    id nsApp = ((id (*)(id, SEL))objc_msgSend)(nsAppCls, sel_registerName("sharedApplication"));
    if (!nsApp) return;
    NSArray *wins = ((id (*)(id, SEL))objc_msgSend)(nsApp, sel_registerName("windows"));
    for (id w in wins) {
        SEL cvSel = sel_registerName("contentView");
        if ([w respondsToSelector:cvSel]) {
            id cv = ((id (*)(id, SEL))objc_msgSend)(w, cvSel);
            FixSceneViewScaleRecursive(cv);
        }
    }
}

// --- 3. Input hooks: NEVER auto-lock cursor; preserve native GCMouse look & buttons ---
static BOOL HookPrefersPointerLocked(id self, SEL _cmd) {
    // Honor Fortnite's own lock request (engages in-match, releases in menus),
    // plus our explicit override. Cache the game's intent for other hooks.
    if (gOrigPrefersPointerLocked) {
        gGameWantsLock = gOrigPrefersPointerLocked(self, _cmd) ? 1 : 0;
    }
    return gFnPointerLock || gGameWantsLock;
}

static NSInteger HookUITouchTypeClean(id self, SEL _cmd) {
    if ((gFnPointerLock || gGameWantsLock || gFnAlwaysPreserveIndirectTouch) && gRealUITouchType) {
        return ((NSInteger (*)(id, SEL))gRealUITouchType)(self, _cmd);
    }
    if (gOrigUITouchType) {
        return gOrigUITouchType(self, _cmd);
    }
    return 0;
}

// Every mouse device: FnMacTweak's captured input + all live GCMouse mice.
// Trackpad and external mouse are SEPARATE GCMouse objects — fix all of them.
static NSArray *AllMouseInputs(void) {
    NSMutableArray *inputs = [NSMutableArray array];
    if (gCapturedMouseInputPtr && *gCapturedMouseInputPtr) {
        [inputs addObject:*gCapturedMouseInputPtr];
    }
    Class gcMouseCls = NSClassFromString(@"GCMouse");
    id mice = gcMouseCls ? ((id (*)(id, SEL))objc_msgSend)((id)gcMouseCls, sel_registerName("mice")) : nil;
    for (id m in mice) {
        id inp = ((id (*)(id, SEL))objc_msgSend)(m, sel_registerName("mouseInput"));
        if (inp && ![inputs containsObject:inp]) [inputs addObject:inp];
    }
    // Fallback for systems without +[GCMouse mice]
    if (inputs.count <= 1 && gcMouseCls) {
        id cur = ((id (*)(id, SEL))objc_msgSend)((id)gcMouseCls, sel_registerName("current"));
        id inp = cur ? ((id (*)(id, SEL))objc_msgSend)(cur, sel_registerName("mouseInput")) : nil;
        if (inp && ![inputs containsObject:inp]) [inputs addObject:inp];
    }
    return inputs;
}

static void DisarmMouseButtonSuppression(void) {
    for (id mouseInput in AllMouseInputs()) {
    NSArray *propNames = @[@"leftButton", @"rightButton", @"middleButton"];
    for (NSString *prop in propNames) {
        SEL s = sel_registerName([prop UTF8String]);
        if ([mouseInput respondsToSelector:s]) {
            id btn = ((id (*)(id, SEL))objc_msgSend)(mouseInput, s);
            if (btn) {
                objc_removeAssociatedObjects(btn);
            }
        }
    }
    SEL auxSel = sel_registerName("auxiliaryButtons");
    if ([mouseInput respondsToSelector:auxSel]) {
        NSArray *aux = ((id (*)(id, SEL))objc_msgSend)(mouseInput, auxSel);
        for (id btn in aux) {
            objc_removeAssociatedObjects(btn);
        }
    }
    }
}

static void EnsureCursorFree(void) {
    if (!gCGAssociate) {
        gCGAssociate = (CGAssociateFn)dlsym(RTLD_DEFAULT, "CGAssociateMouseAndMouseCursorPosition");
    }
    if (gCGAssociate) {
        gCGAssociate(true);
    }
    CGDisplayShowCursor(kCGDirectMainDisplay);
}

void FnKBMSetPointerLock(BOOL locked) {
    gFnPointerLock = locked ? 1 : 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!locked) {
            EnsureCursorFree();
            if (gMouseLocked) *gMouseLocked = 0;
        }
        Class uiAppCls = NSClassFromString(@"UIApplication");
        if (uiAppCls) {
            id app = ((id (*)(id, SEL))objc_msgSend)(uiAppCls, sel_registerName("sharedApplication"));
            NSArray *wins = ((id (*)(id, SEL))objc_msgSend)(app, sel_registerName("windows"));
            for (id w in wins) {
                id rvc = ((id (*)(id, SEL))objc_msgSend)(w, sel_registerName("rootViewController"));
                if (rvc && [rvc respondsToSelector:sel_registerName("setNeedsUpdateOfPrefersPointerLocked")]) {
                    ((void (*)(id, SEL))objc_msgSend)(rvc, sel_registerName("setNeedsUpdateOfPrefersPointerLocked"));
                }
            }
        }
        NSLog(@"[FnKBMBridge] pointerLock -> %d", (int)locked);
    });
}

static void UnwrapNativeMouseMovedHandler(void) {
    if (!gDirectActive) return;
    // Recover GameController's real -[GCMouseInput setMouseMovedHandler:] IMP saved by FnMacTweak
    if (!gRealSetMouseMovedHandler) {
        IMP candidate = *(IMP *)((uintptr_t)gDirectActive - 0xb40);
        Dl_info info;
        if (candidate && dladdr((void *)candidate, &info) && info.dli_fname && strstr(info.dli_fname, "GameController")) {
            gRealSetMouseMovedHandler = candidate;
            Class gcMouseCls = NSClassFromString(@"GCMouseInput");
            if (gcMouseCls) {
                Method m = class_getInstanceMethod(gcMouseCls, sel_registerName("setMouseMovedHandler:"));
                if (m && method_getImplementation(m) != gRealSetMouseMovedHandler) {
                    method_setImplementation(m, gRealSetMouseMovedHandler);
                    NSLog(@"[FnKBMBridge] restored GameController -[GCMouseInput setMouseMovedHandler:]=%p", gRealSetMouseMovedHandler);
                }
            }
        }
    }
    if (!gUnwrappedMouseMoved && gRealSetMouseMovedHandler && gCapturedMouseInputPtr && gOriginalMouseHandlerPtr) {
        id mouseInput = *gCapturedMouseInputPtr;
        id origHandler = *gOriginalMouseHandlerPtr;
        if (mouseInput && origHandler) {
            ((void (*)(id, SEL, id))gRealSetMouseMovedHandler)(mouseInput, sel_registerName("setMouseMovedHandler:"), origHandler);
            NSLog(@"[FnKBMBridge] restored Fortnite native mouseMovedHandler=%p on mouseInput=%p", origHandler, mouseInput);
        }
    }
    // The LIVE GCMouse.current.mouseInput is a different object than g_capturedMouseInput —
    // it still holds FnMacTweak's captured handler (dead-ends deltas when direct=0).
    if (gRealSetMouseMovedHandler && gOriginalMouseHandlerPtr) {
        id origHandler = *gOriginalMouseHandlerPtr;
        // Wrap the game's handler so deltas are scaled by gFnMouseScale (tunable
        // via Documents/fnsens.txt — read every tick, no rebuild needed).
        if (!sMoveWrapBlock && origHandler) {
            id oh = origHandler;
            sMoveWrapBlock = [^(id m, float dx, float dy) {
                ((void (^)(id, float, float))oh)(m, dx * gFnMouseScale, dy * gFnMouseScale);
            } copy];
        }
        // Install on EVERY mouse device — trackpad and external mouse are
        // separate GCMouse objects, and the non-current one keeps the tweak's
        // dead-end handler otherwise. Use the normal setter: it stores on
        // every input (the tweak's swizzled setter forwards), while the
        // recovered raw IMP silently no-ops on non-captured inputs.
        for (id liveInput in AllMouseInputs()) {
            id h = ((id (*)(id, SEL))objc_msgSend)(liveInput, sel_registerName("mouseMovedHandler"));
            if (!h || h == sMoveWrapBlock) { gUnwrappedMouseMoved = YES; continue; }
            // If this input already runs one of OUR per-input wrappers, skip it.
            if (sInputWraps && CFSetContainsValue(sInputWraps, (__bridge const void *)h)) { gUnwrappedMouseMoved = YES; continue; }
            void *inv = h ? *(void **)((__bridge void *)h + 0x10) : NULL;
            Dl_info hi;
            BOOL isGameHandler = inv && dladdr(inv, &hi) && hi.dli_fname && strstr(hi.dli_fname, "FortniteClient");
            // Priority 1: the input's own handler is provably the game's native
            // one -> wrap THAT scaled (covers sensitivity on inputs the tweak
            // never touched, and self-heals after any re-capture).
            // Priority 2: tweak's dead-end / unresolvable handler -> install the
            // global scaled wrapper around the saved original, if resolved.
            id hToInstall = nil;
            if (isGameHandler) {
                if (!sInputWraps) sInputWraps = CFSetCreateMutable(NULL, 0, NULL);
                id oh = h;
                hToInstall = [^(id m, float dx, float dy) {
                    ((void (^)(id, float, float))oh)(m, dx * gFnMouseScale, dy * gFnMouseScale);
                } copy];
                CFSetAddValue(sInputWraps, (__bridge const void *)hToInstall);
            } else {
                hToInstall = sMoveWrapBlock ? sMoveWrapBlock : origHandler;
            }
            if (hToInstall) {
                ((void (*)(id, SEL, id))objc_msgSend)(liveInput, sel_registerName("setMouseMovedHandler:"), hToInstall);
                NSLog(@"[FnKBMBridge] installed scaled mouseMovedHandler on mouseInput=%p (src=%s)", liveInput, isGameHandler ? "native" : "global");
            }
            gUnwrappedMouseMoved = YES;
        }
    }
}

static void FnKBMResolve(void) {
    if (!gDirectActive) {
        gDirectActive = (uint8_t *)dlsym(RTLD_DEFAULT, "isGCMouseDirectActive");
    }
    if (!gMouseLocked) {
        gMouseLocked = (uint8_t *)dlsym(RTLD_DEFAULT, "isMouseLocked");
    }
    if (!gControllerMode) {
        gControllerMode = (uint8_t *)dlsym(RTLD_DEFAULT, "isControllerModeEnabled");
    }
    if (!gCapturedMouseInputPtr) {
        gCapturedMouseInputPtr = (__unsafe_unretained id *)dlsym(RTLD_DEFAULT, "g_capturedMouseInput");
    }
    if (!gOriginalMouseHandlerPtr) {
        gOriginalMouseHandlerPtr = (__unsafe_unretained id *)dlsym(RTLD_DEFAULT, "g_originalMouseHandler");
    }
    if (gDirectActive) {
        static BOOL logged = NO;
        if (!logged) {
            logged = YES;
            NSLog(@"[FnKBMBridge] resolved direct=%p locked=%p ctrl=%p mousePtr=%p origHandlerPtr=%p",
                  gDirectActive, gMouseLocked, gControllerMode, gCapturedMouseInputPtr, gOriginalMouseHandlerPtr);
        }
    }
}

static void InstallInputHooks(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class vcCls = NSClassFromString(@"IOSViewController");
    if (vcCls) {
        Method mPL = class_getInstanceMethod(vcCls, sel_registerName("prefersPointerLocked"));
        if (mPL) {
            gOrigPrefersPointerLocked = (BOOL (*)(id, SEL))method_getImplementation(mPL);
            method_setImplementation(mPL, (IMP)HookPrefersPointerLocked);
            NSLog(@"[FnKBMBridge] hooked IOSViewController prefersPointerLocked (default=0 unlocked)");
        }
    }
    Class touchCls = NSClassFromString(@"UITouch");
    if (touchCls) {
        Method mType = class_getInstanceMethod(touchCls, sel_registerName("type"));
        if (mType) {
            IMP curImp = method_getImplementation(mType);
            Dl_info info;
            if (dladdr((void *)curImp, &info) && info.dli_fname && strstr(info.dli_fname, "UIKitCore")) {
                gRealUITouchType = curImp;
            } else if (gDirectActive) {
                IMP candidate = *(IMP *)((uintptr_t)gDirectActive - 0xb18);
                if (candidate && dladdr((void *)candidate, &info) && info.dli_fname && strstr(info.dli_fname, "UIKitCore")) {
                    gRealUITouchType = candidate;
                }
            }
            if (gRealUITouchType) {
                gOrigUITouchType = (NSInteger (*)(id, SEL))curImp;
                method_setImplementation(mType, (IMP)HookUITouchTypeClean);
            }
        }
    }
    installed = YES;
}

static void FnKBMApply(void) {
    FnKBMResolve();
    InstallDisplaySwizzles();

    // Auto-lock: tail FortniteGame.log for the engine's own input-mode transitions.
    // "New (ECommonInputMode::Game)" = gameplay (lock); "New (ECommonInputMode::All)" or
    // "::Menu)" = UI open (unlock). bShowMouseCursor is avoided — it also flips during ADS.
    static NSFileHandle *sLogFH = nil;
    if (!sLogFH) {
        NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:
                       @"Documents/FortniteGame/Saved/Logs/FortniteGame.log"];
        sLogFH = [NSFileHandle fileHandleForReadingAtPath:p];
        if (sLogFH) [sLogFH seekToEndOfFile];
    }
    NSString *logChunk = nil;
    if (sLogFH) {
        NSData *chunk = [sLogFH readDataToEndOfFile];
        if (chunk.length > 0) {
            logChunk = [[NSString alloc] initWithData:chunk encoding:NSUTF8StringEncoding];
        }
    }

    // Gate: stay inert until the game UI is live. The install-bundle patcher
    // races with main-queue work done during it (CG calls, swizzle installs,
    // view walks) and loses completion events -> download wedges mid-way.
    // First ECommonInputMode transition = HUD is up = safe to engage.
    if (!gGameUIReady) {
        if (logChunk && [logChunk rangeOfString:@"ECommonInputMode"].location != NSNotFound) {
            gGameUIReady = YES;
            InstallInputHooks();
            NSLog(@"[FnKBMBridge] game UI live — enabling input/display fixes");
        } else {
            return;
        }
    }

    // Mouse sensitivity knob: Documents/fnsens.txt (float, default 1.0)
    NSString *sv = [NSString stringWithContentsOfFile:
                    [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/fnsens.txt"]
                    encoding:NSUTF8StringEncoding error:nil];
    if (sv.length) {
        float v = [sv floatValue];
        if (v > 0.01f && v < 50.0f) gFnMouseScale = v;
    }
    static int sTick = 0;
    if (++sTick % 20 == 1) {
        FixAllSceneViews();
    }

    if (logChunk) {
        NSString *s = logChunk;
        {
            NSRange g = [s rangeOfString:@"New (ECommonInputMode::Game)" options:NSBackwardsSearch];
            NSRange m = [s rangeOfString:@"New (ECommonInputMode::All)" options:NSBackwardsSearch];
            NSRange mm = [s rangeOfString:@"New (ECommonInputMode::Menu)" options:NSBackwardsSearch];
            if (mm.location != NSNotFound && (m.location == NSNotFound || mm.location > m.location)) m = mm;
            if (g.location != NSNotFound && (m.location == NSNotFound || g.location > m.location)) {
                if (!gFnPointerLock) FnKBMSetPointerLock(YES);
            } else if (m.location != NSNotFound && (g.location == NSNotFound || m.location > g.location)) {
                // Game->All also fires on ADS (CaptureDuringRightMouseDown) — only
                // unlock if RMB isn't currently held (a real menu, not aim-down-sights).
                BOOL rmb = NO;
                for (id liveInput in AllMouseInputs()) {
                    id rb = ((id (*)(id, SEL))objc_msgSend)(liveInput, sel_registerName("rightButton"));
                    if (rb && ((int (*)(id, SEL))objc_msgSend)(rb, sel_registerName("isPressed"))) { rmb = YES; break; }
                }
                if (gFnPointerLock && !rmb) FnKBMSetPointerLock(NO);
            }
        }
    }

    // Guarantee unlocked state ONLY when neither us nor the game wants lock —
    // never let FnMacTweak's Option/L bug trap the cursor outside gameplay.
    if (!gFnPointerLock && !gGameWantsLock) {
        if (gMouseLocked && *gMouseLocked != 0) {
            *gMouseLocked = 0;
        }
        EnsureCursorFree();
    }

    // Keep isGCMouseDirectActive = 0 so FnMacTweak's NSEvent local monitor NEVER eats clicks!
    // Mouse look works directly via Fortnite's unwrapped native GCMouseInput.mouseMovedHandler.
    if (gDirectActive && *gDirectActive != 0) {
        *gDirectActive = 0;
    }
    UnwrapNativeMouseMovedHandler();
    // Clear FnMacTweak's associated suppression tags so native LMB/RMB/MMB/aux buttons work
    DisarmMouseButtonSuppression();

    if (gRealUITouchType) {
        Class touchCls = NSClassFromString(@"UITouch");
        if (touchCls) {
            Method mType = class_getInstanceMethod(touchCls, sel_registerName("type"));
            if (mType && method_getImplementation(mType) != (IMP)HookUITouchTypeClean) {
                gOrigUITouchType = (NSInteger (*)(id, SEL))method_getImplementation(mType);
                method_setImplementation(mType, (IMP)HookUITouchTypeClean);
            }
        }
    }
    Class vcCls = NSClassFromString(@"IOSViewController");
    if (vcCls) {
        Method mPL = class_getInstanceMethod(vcCls, sel_registerName("prefersPointerLocked"));
        if (mPL && method_getImplementation(mPL) != (IMP)HookPrefersPointerLocked) {
            gOrigPrefersPointerLocked = (BOOL (*)(id, SEL))method_getImplementation(mPL);
            method_setImplementation(mPL, (IMP)HookPrefersPointerLocked);
        }
    }
}

__attribute__((constructor)) static void FnKBMBridgeInit(void) {
    InstallDisplaySwizzles();
    InstallAudioSessionHook();

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        FnKBMResolve();
        FnKBMApply();

        // Always unlock on focus loss
        [[NSNotificationCenter defaultCenter] addObserverForName:@"NSApplicationDidResignActiveNotification"
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *n) {
            if (gFnPointerLock || (gMouseLocked && *gMouseLocked)) {
                FnKBMSetPointerLock(NO);
            }
        }];

        gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                        dispatch_get_main_queue());
        dispatch_source_set_timer(gTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_SEC / 4);
        dispatch_source_set_event_handler(gTimer, ^{
            FnKBMApply();
        });
        dispatch_resume(gTimer);
        NSLog(@"[FnKBMBridge] initialized (cursor unlocked by default, display 1:1 landscape, audio fix, native GCMouse)");
    });
}
