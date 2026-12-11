// IrisXeMTLTahoe.m - v0.70.34: pipeline calls macOS 26 Tahoe uses that IrisXeMTLDriver.m does not answer yet.
//
// Linked AFTER IrisXeMTLDriver.m into the same bundle: constructors run in link order, so IrisXeMTLDevice already
// exists (made and registered by xe_register) when xe_tahoe_register runs. Kept in its own small file so it can be
// changed without touching the big driver file.
//
// Issue #8: on Tahoe, WindowServer aborts in CA::OGL::MetalContext::get_compute_pipeline for compute_average_luma
// (Liquid Glass backdrop luma) and our compiler never sees that shader. 0.70.33's "not replaced" log listed these
// _MTLDevice methods; here they go to our own newComputePipelineStateWithFunction:error: (our compiler).
// Their completion handlers are SPI, so the number of arguments is read from the block's own signature:
// (pipeline), (pipeline, error) or (pipeline, reflection, error).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <os/log.h>
#import <Metal/Metal.h>
#include <sys/stat.h>
#include <unistd.h>

static os_log_t tLog;

struct XeBlockDesc { unsigned long reserved, size; const void *rest[]; };
struct XeBlock { void *isa; int flags, reserved; void *invoke; struct XeBlockDesc *desc; };

static void callPipeHandler(id block, id pipe, NSError *e) {
    if (!block) return;
    struct XeBlock *b = (struct XeBlock *)block;
    NSUInteger n = 3;
    if (b->flags & (1 << 30)) {                                       // BLOCK_HAS_SIGNATURE
        const char *sig = (const char *)b->desc->rest[(b->flags & (1 << 25)) ? 2 : 0];   // after copy/dispose helpers
        NSMethodSignature *ms = sig ? [NSMethodSignature signatureWithObjCTypes:sig] : nil;
        if (ms) n = ms.numberOfArguments - 1;                         // argument 0 is the block itself
    }
    if (n >= 3) ((void (*)(id, id, id, NSError *))b->invoke)(block, pipe, nil, e);
    else if (n == 2) ((void (*)(id, id, NSError *))b->invoke)(block, pipe, e);
    else ((void (*)(id, id))b->invoke)(block, pipe);
}

// the descriptor's compute function, compiled by our newComputePipelineStateWithFunction:error: (returns +1)
static id compileDesc(id self, SEL cmd, id desc, NSError **err) {
    id fn = desc ? ((id (*)(id, SEL))objc_msgSend)(desc, sel_registerName("computeFunction")) : nil;
    id name = fn ? ((id (*)(id, SEL))objc_msgSend)(fn, sel_registerName("name")) : nil;
    os_log(tLog, "IrisXeMTL: %{public}s for %{public}@", sel_getName(cmd), name ?: @"?");
    if (!fn) {
        if (err) *err = [NSError errorWithDomain:@"IrisXeMTLCompiler" code:2
                                        userInfo:@{ NSLocalizedDescriptionKey : @"descriptor has no compute function" }];
        return nil;
    }
    return ((id (*)(id, SEL, id, NSError **))objc_msgSend)(self, sel_registerName("newComputePipelineStateWithFunction:error:"), fn, err);
}

static id t_newCPSWithDescriptorErr(id self, SEL _cmd, id desc, NSError **err) {
    return compileDesc(self, _cmd, desc, err);
}
static void t_newCPSWithDescriptorHandler(id self, SEL _cmd, id desc, id handler) {
    NSError *e = nil;
    id p = compileDesc(self, _cmd, desc, &e);
    callPipeHandler(handler, p, e);
    [p release];
}
static void t_newPrecompiledCPS(id self, SEL _cmd, id desc, NSUInteger opts, id cache, id handler) {
    NSError *e = nil;
    id p = compileDesc(self, _cmd, desc, &e);
    callPipeHandler(handler, p, e);
    [p release];
}

// ---- v0.70.38 (issue #8, Liquid Glass noise) ----
// WindowServer asks its buffers for [MTLBuffer newTiledTextureWithDescriptor:offset:bytesPerRow:] (log: MISSING -> 0).
// Our GPU memory has one layout for buffer textures, so it gets the same texture as newTextureWithDescriptor:offset:
// bytesPerRow: (a nil texture here may be the glass backdrop that never gets drawn).
static id t_bufNewTiledTexture(id self, SEL _cmd, id desc, NSUInteger off, NSUInteger bpr) {
    id t = ((id (*)(id, SEL, id, NSUInteger, NSUInteger))objc_msgSend)(self,
            sel_registerName("newTextureWithDescriptor:offset:bytesPerRow:"), desc, off, bpr);
    static int n;
    if (n++ < 20)
        os_log(tLog, "IrisXeMTL: newTiledTextureWithDescriptor: format %lu %lux%lu mips %lu offset %lu bytesPerRow %lu -> %{public}s",
               (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, sel_registerName("pixelFormat")),
               (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, sel_registerName("width")),
               (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, sel_registerName("height")),
               (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, sel_registerName("mipmapLevelCount")),
               (unsigned long)off, (unsigned long)bpr, t ? "texture" : "nil");
    return t;
}
// The render encoder's memoryBarrierWithScope:afterStages:beforeStages: (log: MISSING -> 0). Draws already flush
// between each other when one reads what another wrote, so it has nothing more to do; answered so it is counted.
static void t_rMemoryBarrier(id self, SEL _cmd, NSUInteger scope, NSUInteger after, NSUInteger before) {
    static int n;
    if (n++ < 5) os_log(tLog, "IrisXeMTL: render memoryBarrier scope %lu after 0x%lx before 0x%lx",
                        (unsigned long)scope, (unsigned long)after, (unsigned long)before);
}
// Which textures WindowServer's fragment shaders sample (once per kind, 80 at most): size, format, mip levels,
// where its memory comes from and its label. Shows what the glass reads as its backdrop.
static IMP gOrigSetFTex, gOrigSetFTexs;
static void noteTex(id t, NSUInteger idx) {
    if (!t) return;
    static NSMutableSet *seen;
    static int lines;
    NSUInteger pf = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("pixelFormat"));
    NSUInteger w = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("width"));
    NSUInteger h = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("height"));
    NSUInteger lv = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("mipmapLevelCount"));
    NSUInteger use = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("usage"));
    void *ios = ((void *(*)(id, SEL))objc_msgSend)(t, sel_registerName("iosurface"));
    id buf = ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("buffer"));
    id label = ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("label"));
    NSString *k = [NSString stringWithFormat:@"%lu-%lu-%lu-%lu-%lu-%d-%d-%@", (unsigned long)idx, (unsigned long)pf,
                   (unsigned long)(w > 512 ? 512 : w), (unsigned long)lv, (unsigned long)use, ios != NULL, buf != nil, label ?: @""];
    @synchronized ([NSObject class]) {
        if (!seen) seen = [NSMutableSet new];
        if (lines >= 80 || [seen containsObject:k]) return;
        [seen addObject:k];
        lines++;
    }
    os_log(tLog, "IrisXeMTL: fragment texture %lu: format %lu %lux%lu mips %lu usage 0x%lx %{public}s%{public}s label %{public}@",
           (unsigned long)idx, (unsigned long)pf, (unsigned long)w, (unsigned long)h, (unsigned long)lv, (unsigned long)use,
           ios ? "IOSurface " : "", buf ? "on a buffer " : "", label ?: @"-");
}
// ---- v0.70.39: what the glass reads, as pixels ----
// `sudo touch /var/tmp/irisxe-glass-dump`: WindowServer saves the textures its fragment shaders sample at slots 3 and 4
// (the glass shaders' backdrop and shape) as raw files in /var/tmp/irisxe-glass/ - every mip level, read when the command
// buffer has finished - 24 textures at most per WindowServer run. Shows whether the backdrop is already noise (it was
// made wrongly) or clean (the glass shader computes wrong values).
static NSUInteger bppOf(NSUInteger pf) {
    switch (pf) {
    case 1: case 10: return 1;                                     // A8 / R8
    case 25: case 30: return 2;                                    // R16Float / RG8
    case 55: case 70: case 71: case 80: case 81: case 90: case 94: return 4;
    case 115: return 8;                                            // RGBA16Float
    default: return 0;
    }
}
static int gDumps;
static void dumpMaybe(id enc, id t, NSUInteger idx) {
    if (!t || (idx != 3 && idx != 4) || gDumps >= 24) return;
    static uint32_t tick;
    static bool armed;
    if ((tick++ & 31) == 0) armed = access("/var/tmp/irisxe-glass-dump", F_OK) == 0;
    if (!armed) return;
    NSUInteger pf = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("pixelFormat"));
    NSUInteger bpp = bppOf(pf);
    NSUInteger w = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("width"));
    NSUInteger h = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("height"));
    NSUInteger lv = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("mipmapLevelCount"));
    NSUInteger type = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("textureType"));
    if (!bpp || type != 2 || w * h > 4096 * 4096 || ![t respondsToSelector:sel_registerName("getBytes:bytesPerRow:fromRegion:mipmapLevel:")]) return;
    id cb = [enc respondsToSelector:sel_registerName("commandBuffer")] ? ((id (*)(id, SEL))objc_msgSend)(enc, sel_registerName("commandBuffer")) : nil;
    if (!cb) return;
    id label = ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("label"));
    NSString *ls = [[(label ?: @"-") description] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    // only the kinds the glass can read (backdrops, Core Animation surfaces and offscreen images), each kind once
    if ([ls rangeOfString:@"Backdrop"].location == NSNotFound && [ls rangeOfString:@"coreanimation.surface"].location == NSNotFound &&
        [ls rangeOfString:@"ImageOffscreen"].location == NSNotFound) return;
    if (ls.length > 60) ls = [ls substringToIndex:60];
    static NSMutableSet *done;
    NSString *k = [NSString stringWithFormat:@"%lu-%@-%lu-%lu-%lu-%lu", (unsigned long)idx, ls, (unsigned long)pf,
                   (unsigned long)w, (unsigned long)h, (unsigned long)lv];
    int n;
    @synchronized ([NSObject class]) {
        if (!done) done = [NSMutableSet new];
        if (gDumps >= 24 || [done containsObject:k]) return;
        [done addObject:k];
        n = ++gDumps;
    }
    [t retain];
    ((void (*)(id, SEL, id))objc_msgSend)(cb, sel_registerName("addCompletedHandler:"), ^(id b) {
        @autoreleasepool {
        mkdir("/var/tmp/irisxe-glass", 0777);
        chmod("/var/tmp/irisxe-glass", 0777);
        for (NSUInteger l = 0; l < lv && l < 16; l++) {
            NSUInteger lw = MAX(w >> l, 1), lh = MAX(h >> l, 1);
            NSMutableData *d = [NSMutableData dataWithLength:lw * lh * bpp];
            MTLRegion r = MTLRegionMake2D(0, 0, lw, lh);
            ((void (*)(id, SEL, void *, NSUInteger, MTLRegion, NSUInteger))objc_msgSend)(t,
                sel_registerName("getBytes:bytesPerRow:fromRegion:mipmapLevel:"), d.mutableBytes, lw * bpp, r, l);
            NSString *fp = [NSString stringWithFormat:@"/var/tmp/irisxe-glass/%02d-slot%lu-%@-f%lu-%lux%lu-L%lu.raw", n,
                            (unsigned long)idx, ls, (unsigned long)pf, (unsigned long)lw, (unsigned long)lh, (unsigned long)l];
            [d writeToFile:fp atomically:NO];
        }
        [t release];
        }
    });
    os_log(tLog, "IrisXeMTL: glass dump %d: slot %lu %{public}@ format %lu %lux%lu mips %lu", n, (unsigned long)idx, ls,
           (unsigned long)pf, (unsigned long)w, (unsigned long)h, (unsigned long)lv);
}
// how WindowServer fills its textures: every kind of render pass (colour attachment 0) and generateMipmaps, once each
static IMP gOrigRenderEnc, gOrigGenMips;
static id t_renderEnc(id self, SEL _cmd, id rpd) {
    static NSMutableSet *seen;
    static int lines;
    id ca = rpd ? ((id (*)(id, SEL, NSUInteger))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(rpd, sel_registerName("colorAttachments")),
                                                             sel_registerName("objectAtIndexedSubscript:"), 0) : nil;
    id t = ca ? ((id (*)(id, SEL))objc_msgSend)(ca, sel_registerName("texture")) : nil;
    if (t) {
        NSUInteger lvl = ((NSUInteger (*)(id, SEL))objc_msgSend)(ca, sel_registerName("level"));
        NSUInteger load = ((NSUInteger (*)(id, SEL))objc_msgSend)(ca, sel_registerName("loadAction"));
        NSUInteger store = ((NSUInteger (*)(id, SEL))objc_msgSend)(ca, sel_registerName("storeAction"));
        NSUInteger pf = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("pixelFormat"));
        NSUInteger w = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("width"));
        NSUInteger h = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("height"));
        NSUInteger lv = ((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("mipmapLevelCount"));
        id label = ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("label"));
        NSString *k = [NSString stringWithFormat:@"%lu-%lu-%lu-%lu-%lu-%lu-%@", (unsigned long)lvl, (unsigned long)load,
                       (unsigned long)store, (unsigned long)pf, (unsigned long)(w > 512 ? 512 : w), (unsigned long)lv, label ?: @""];
        bool log = false;
        @synchronized ([NSObject class]) {
            if (!seen) seen = [NSMutableSet new];
            if (lines < 80 && ![seen containsObject:k]) { [seen addObject:k]; lines++; log = true; }
        }
        if (log) os_log(tLog, "IrisXeMTL: render pass into format %lu %lux%lu mips %lu level %lu load %lu store %lu label %{public}@",
                        (unsigned long)pf, (unsigned long)w, (unsigned long)h, (unsigned long)lv, (unsigned long)lvl,
                        (unsigned long)load, (unsigned long)store, label ?: @"-");
    }
    return ((id (*)(id, SEL, id))gOrigRenderEnc)(self, _cmd, rpd);
}
static void t_genMips(id self, SEL _cmd, id t) {
    static int n;
    if (n++ < 20) {
        id label = t ? ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("label")) : nil;
        os_log(tLog, "IrisXeMTL: generateMipmaps for %{public}@ (%lu levels)", label ?: @"-",
               t ? (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(t, sel_registerName("mipmapLevelCount")) : 0ul);
    }
    ((void (*)(id, SEL, id))gOrigGenMips)(self, _cmd, t);
}
static void t_setFTex(id self, SEL _cmd, id t, NSUInteger idx) {
    dumpMaybe(self, t, idx);
    noteTex(t, idx);
    ((void (*)(id, SEL, id, NSUInteger))gOrigSetFTex)(self, _cmd, t, idx);
}
static void t_setFTexs(id self, SEL _cmd, const id *ts, NSRange r) {
    for (NSUInteger i = 0; ts && i < r.length; i++) { dumpMaybe(self, ts[i], r.location + i); noteTex(ts[i], r.location + i); }
    ((void (*)(id, SEL, const id *, NSRange))gOrigSetFTexs)(self, _cmd, ts, r);
}
static void xe_tahoe_glass(void) {
    Class b = objc_getClass("IrisXeMTLBuffer");
    if (b) {
        BOOL ok = class_addMethod(b, sel_registerName("newTiledTextureWithDescriptor:offset:bytesPerRow:"),
                                  (IMP)t_bufNewTiledTexture, "@40@0:8@16Q24Q32");
        os_log(tLog, "IrisXeMTL: buffer newTiledTextureWithDescriptor: %{public}s", ok ? "now ours" : "already there");
    }
    Class r = objc_getClass("IrisXeMTLRenderCommandEncoder");
    if (!r) return;
    class_addMethod(r, sel_registerName("memoryBarrierWithScope:afterStages:beforeStages:"), (IMP)t_rMemoryBarrier, "v40@0:8Q16Q24Q32");
    const char *pn = getprogname();
    if (!pn || strcmp(pn, "WindowServer")) return;    // the texture log: WindowServer only
    Method m1 = class_getInstanceMethod(r, sel_registerName("setFragmentTexture:atIndex:"));
    Method m2 = class_getInstanceMethod(r, sel_registerName("setFragmentTextures:withRange:"));
    if (m1) gOrigSetFTex = method_setImplementation(m1, (IMP)t_setFTex);
    if (m2) gOrigSetFTexs = method_setImplementation(m2, (IMP)t_setFTexs);
    Method m3 = class_getInstanceMethod(objc_getClass("IrisXeMTLCommandBuffer"), sel_registerName("renderCommandEncoderWithDescriptor:"));
    Method m4 = class_getInstanceMethod(objc_getClass("IrisXeMTLBlitCommandEncoder"), sel_registerName("generateMipmapsForTexture:"));
    if (m3) gOrigRenderEnc = method_setImplementation(m3, (IMP)t_renderEnc);    // v0.70.39
    if (m4) gOrigGenMips = method_setImplementation(m4, (IMP)t_genMips);
}

__attribute__((constructor))
static void xe_tahoe_register(void) {
    tLog = os_log_create("com.irisxe.IrisXeMTLDriver", "device");
    Class c = objc_getClass("IrisXeMTLDevice");
    if (!c) return;                                   // device hidden in this process (or not made)
    struct { const char *sel; IMP imp; const char *types; } m[] = {
        { "newComputePipelineStateWithDescriptor:error:", (IMP)t_newCPSWithDescriptorErr, "@32@0:8@16^@24" },
        { "newComputePipelineStateWithDescriptor:completionHandler:", (IMP)t_newCPSWithDescriptorHandler, "v32@0:8@16@?24" },
        { "newPrecompiledComputePipelineStateWithDescriptor:options:pipelineCache:completionHandler:",
          (IMP)t_newPrecompiledCPS, "v48@0:8@16Q24@32@?40" },
    };
    for (unsigned i = 0; i < sizeof(m) / sizeof(m[0]); i++) {
        BOOL ok = class_addMethod(c, sel_registerName(m[i].sel), m[i].imp, m[i].types);
        os_log(tLog, "IrisXeMTL: Tahoe pipeline call %{public}s: %{public}s", m[i].sel, ok ? "now ours" : "already there");
    }
    xe_tahoe_glass();                                 // v0.70.38
}
