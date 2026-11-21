#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/sysctl.h>

static IMP orig_physMem, orig_name, orig_family, orig_workset, orig_lang;

static unsigned long long fake_phys(id s, SEL c){ return 17179869184ULL; } // 16GB
static id fake_name(id s, SEL c){ return @"Apple A17 Pro"; }
static BOOL fake_family(id s, SEL c, long long f){ return YES; }
static unsigned long long fake_workset(id s, SEL c){ return 4294967296ULL; }
static unsigned long long fake_lang(id s, SEL c){ return 3; } // MTLLanguageVersion3_1

__attribute__((constructor)) static void viabfix_init(){
    // NSProcessInfo.physicalMemory -> 16GB
    Method m=class_getInstanceMethod([NSProcessInfo class],@selector(physicalMemory));
    if(m){ orig_physMem=method_getImplementation(m); method_setImplementation(m,(IMP)fake_phys); }
    NSLog(@"[ViabilityFix] physicalMemory spoofed");
    // MTLDevice: get class via system default device
    id dev=MTLCreateSystemDefaultDevice();
    if(dev){
        Class c=object_getClass(dev);
        NSLog(@"[ViabilityFix] MTLDevice class: %s",class_getName(c));
        Method mn=class_getInstanceMethod(c,@selector(name));
        if(mn){ orig_name=method_getImplementation(mn); method_setImplementation(mn,(IMP)fake_name); }
        // supportsFamily: -> YES for all GPU families
        Method mf=class_getInstanceMethod(c,@selector(supportsFamily:));
        if(mf){ orig_family=method_getImplementation(mf); method_setImplementation(mf,(IMP)fake_family); }
        // also supportsFeatureSet: older API
        Method fs=class_getInstanceMethod(c,@selector(supportsFeatureSet:));
        if(fs){ method_setImplementation(fs,(IMP)fake_family); }
        Method mw=class_getInstanceMethod(c,@selector(recommendedMaxWorkingSetSize));
        if(mw){ orig_workset=method_getImplementation(mw); method_setImplementation(mw,(IMP)fake_workset); }
        NSLog(@"[ViabilityFix] MTLDevice spoofed: A17 Pro / all families / 4GB workset");
    }
}
