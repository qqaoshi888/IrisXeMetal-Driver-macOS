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
}
