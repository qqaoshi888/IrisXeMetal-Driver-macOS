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
static void t_setFTex(id self, SEL _cmd, id t, NSUInteger idx) {
    noteTex(t, idx);
    ((void (*)(id, SEL, id, NSUInteger))gOrigSetFTex)(self, _cmd, t, idx);
}
static void t_setFTexs(id self, SEL _cmd, const id *ts, NSRange r) {
    for (NSUInteger i = 0; ts && i < r.length; i++) noteTex(ts[i], r.location + i);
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
