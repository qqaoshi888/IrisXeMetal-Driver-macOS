// irisxe-vtdecode (v0.68.0, decoder list v0.68.3, compare mode v0.69.7): hardware video decoding test.
//   ./irisxe-vtdecode [seconds]                the v0.68 test: a 640x480 clip made here, decoded with the hardware
//                                              decoder required; reports sessions, frames, the first picture's luma
//   ./irisxe-vtdecode --compare [movie] [dir]  v0.69.7: decodes the same frames TWICE - software decoder and hardware
//       decoder - and compares every picture: average difference per plane (Y = brightness, UV = colour), per frame.
//       Clips made here: A 640x480 Main, B 1920x1080 Main, C 1920x1080 High with B-frames (what most movies use);
//       D: the first 60 frames of [movie] (any H.264 .mp4 / .mov). Frames 0, 1, 10 and 40 of each are saved as PNG
//       pictures (software and hardware side by side) in [dir] (default: the current folder).
//   ./irisxe-vtdecode --hevc [movie] [dir]     v0.70.32: HEVC record step (see hevcMain)
//   ./irisxe-vtdecode --choice [movie]         v0.70.7: which decoder does VideoToolbox pick when hardware is only
//       ALLOWED (what QuickTime does) instead of required? Also the GPU ids: Metal devices, the display's GPU, the
//       hardware decoder's GPU; then sessions with "prefer the display's GPU"; then AVPlayer plays [movie] for 4 s
//       (QuickTime's own path) and our driver's job counter shows whether the hardware decoder was used.
// Never waits forever: decoding runs on a second thread with a time limit.
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreVideo/CoreVideo.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <AppKit/AppKit.h>
#include <stdatomic.h>

// v0.68.3: VideoToolbox's decoder list (exported, not in the public headers)
extern OSStatus VTCopyVideoDecoderList(CFDictionaryRef options, CFArrayRef *listOfVideoDecodersOut);
extern const CFStringRef kVTVideoDecoderList_CodecType, kVTVideoDecoderList_DecoderID, kVTVideoDecoderList_DisplayName,
    kVTVideoDecoderList_IsHardwareAccelerated, kVTVideoDecoderList_GPURegistryID;

static NSMutableArray *gSamples;
static CMFormatDescriptionRef gFormat;
static atomic_int gDecoded, gDecodeErrors, gPictures;
static double gMean = -1;

static void encoded(void *ref, void *src, OSStatus st, VTEncodeInfoFlags f, CMSampleBufferRef sb) {
    if (st != noErr || !sb) { printf("  encode error %d\n", (int)st); return; }
    if (!gFormat) { gFormat = CMSampleBufferGetFormatDescription(sb); CFRetain(gFormat); }
    @synchronized (gSamples) { [gSamples addObject:(__bridge id)sb]; }
}
static void decoded(void *ref, void *src, OSStatus st, VTDecodeInfoFlags f, CVImageBufferRef img, CMTime pts, CMTime dur) {
    atomic_fetch_add(&gDecoded, 1);
    if (st != noErr) { atomic_fetch_add(&gDecodeErrors, 1); printf("  frame %lld: decode status %d\n", pts.value, (int)st); return; }
    if (!img) { printf("  frame %lld: no picture\n", pts.value); return; }
    atomic_fetch_add(&gPictures, 1);
    if (gMean < 0 && CVPixelBufferLockBaseAddress(img, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess) {
        const uint8_t *y = CVPixelBufferIsPlanar(img) ? CVPixelBufferGetBaseAddressOfPlane(img, 0) : CVPixelBufferGetBaseAddress(img);
        size_t bpr = CVPixelBufferIsPlanar(img) ? CVPixelBufferGetBytesPerRowOfPlane(img, 0) : CVPixelBufferGetBytesPerRow(img);
        size_t h = CVPixelBufferGetHeight(img), w = CVPixelBufferGetWidth(img);
        double sum = 0; size_t n = 0;
        for (size_t r = 0; y && r < h; r += 8) for (size_t c = 0; c < w && c < bpr; c += 8) { sum += y[r * bpr + c]; n++; }
        gMean = n ? sum / n : 0;
        OSType pf = CVPixelBufferGetPixelFormatType(img);
        printf("  first picture: %zux%zu, format %c%c%c%c, mean luma %.1f (a black or empty picture is ~0-16)\n", w, h,
               (char)(pf >> 24), (char)(pf >> 16), (char)(pf >> 8), (char)pf, gMean);
        CVPixelBufferUnlockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
    }
}

// ---------------------------------------------------------------- v0.69.7: compare mode
typedef struct { int w, h; uint8_t *y, *uv; size_t ylen, uvlen; } Pic;   // a copy of a decoded NV12 picture
static NSMutableDictionary<NSNumber *, NSValue *> *gPics[2];      // [0] software, [1] hardware: pts -> Pic*
static atomic_int gErr[2];

static void keepPic(int side, CVImageBufferRef img, int64_t pts) {
    if (CVPixelBufferLockBaseAddress(img, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return;
    Pic *p = calloc(1, sizeof(Pic));
    p->w = (int)CVPixelBufferGetWidth(img); p->h = (int)CVPixelBufferGetHeight(img);
    p->ylen = (size_t)p->w * p->h; p->uvlen = (size_t)p->w * ((p->h + 1) / 2);
    p->y = calloc(1, p->ylen); p->uv = calloc(1, p->uvlen);
    if (!p->y || !p->uv) { free(p->y); free(p->uv); free(p); CVPixelBufferUnlockBaseAddress(img, kCVPixelBufferLock_ReadOnly); return; }
    if (CVPixelBufferIsPlanar(img) && CVPixelBufferGetPlaneCount(img) == 2) {
        for (int k = 0; k < 2; k++) {
            const uint8_t *s = CVPixelBufferGetBaseAddressOfPlane(img, k);
            size_t bpr = CVPixelBufferGetBytesPerRowOfPlane(img, k), rows = CVPixelBufferGetHeightOfPlane(img, k);
            uint8_t *d = k ? p->uv : p->y;
            size_t dr = k ? (size_t)(p->h + 1) / 2 : (size_t)p->h;
            for (size_t r = 0; s && r < rows && r < dr; r++) memcpy(d + r * p->w, s + r * bpr, (size_t)p->w);
        }
    }
    CVPixelBufferUnlockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
    @synchronized (gPics[side]) { gPics[side][@(pts)] = [NSValue valueWithPointer:p]; }
}
static void decodedSW(void *ref, void *src, OSStatus st, VTDecodeInfoFlags f, CVImageBufferRef img, CMTime pts, CMTime dur) {
    if (st != noErr || !img) { atomic_fetch_add(&gErr[0], 1); return; }
    keepPic(0, img, pts.value);
}
static void decodedHW(void *ref, void *src, OSStatus st, VTDecodeInfoFlags f, CVImageBufferRef img, CMTime pts, CMTime dur) {
    if (st != noErr || !img) { atomic_fetch_add(&gErr[1], 1); return; }
    keepPic(1, img, pts.value);
}
// decode gSamples with one side; false = the session did not open / timed out
static BOOL decodeAll(int side, int limit) {
    __block int status = 1;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *spec = side ? @{ (id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES }
                                  : @{ (id)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: @NO };
        NSDictionary *out = @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) };
        VTDecompressionOutputCallbackRecord cb = { side ? decodedHW : decodedSW, NULL };
        VTDecompressionSessionRef ds = NULL;
        status = VTDecompressionSessionCreate(NULL, gFormat, (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)out, &cb, &ds);
        if (status == noErr) {
            for (id o in gSamples) {
                VTDecodeInfoFlags info = 0;
                if (VTDecompressionSessionDecodeFrame(ds, (__bridge CMSampleBufferRef)o, 0, NULL, &info) != noErr) break;
            }
            VTDecompressionSessionWaitForAsynchronousFrames(ds);
            VTDecompressionSessionInvalidate(ds); CFRelease(ds);
        }
        dispatch_semaphore_signal(done);
    });
    long r = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)limit * NSEC_PER_SEC));
    if (r) printf("    %s decoder: TIMED OUT\n", side ? "hardware" : "software");
    else if (status != noErr) printf("    %s decoder: session refused (%d)\n", side ? "hardware" : "software", status);
    return !r && status == noErr;
}
static double meanAbs(const uint8_t *p, size_t la, const uint8_t *q, size_t lb) {
    size_t n = MIN(la, lb), step = n > 400000 ? 7 : 1, c = 0;
    double s = 0;
    for (size_t i = 0; i < n; i += step) { s += abs((int)p[i] - (int)q[i]); c++; }
    return c ? s / c : 0;
}
static double meanOf(const uint8_t *p, size_t len, size_t from, size_t stride) {
    size_t c = 0; double s = 0;
    for (size_t i = from; i < len; i += stride * 7) { s += p[i]; c++; }
    return c ? s / c : 0;
}
// software (left) and hardware (right) picture of one frame, as a colour PNG
static void savePair(NSString *dir, NSString *name, Pic *sw, Pic *hw) {
    int w = sw->w, h = sw->h, W = w * 2 + 8;
    NSMutableData *rgb = [NSMutableData dataWithLength:(size_t)W * h * 4];
    uint8_t *o = rgb.mutableBytes;
    for (int side = 0; side < 2; side++) {
        Pic *p = side ? hw : sw;
        if (!p || p->w != w || p->h != h) continue;
        const uint8_t *Y = p->y, *UV = p->uv;
        for (int r = 0; r < h; r++) for (int c = 0; c < w; c++) {
            double yy = 1.164 * (Y[r * w + c] - 16), u = UV[(r / 2) * w + (c & ~1)] - 128, v = UV[(r / 2) * w + (c & ~1) + 1] - 128;
            int R = (int)(yy + 1.596 * v), G = (int)(yy - 0.392 * u - 0.813 * v), B = (int)(yy + 2.017 * u);
            uint8_t *d = o + ((size_t)r * W + c + side * (w + 8)) * 4;
            d[0] = (uint8_t)MAX(0, MIN(255, R)); d[1] = (uint8_t)MAX(0, MIN(255, G)); d[2] = (uint8_t)MAX(0, MIN(255, B)); d[3] = 255;
        }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)rgb);
    CGImageRef img = CGImageCreate(W, h, 8, 32, (size_t)W * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, dp, NULL, false, kCGRenderingIntentDefault);
    NSURL *url = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:name]];
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (d && img) { CGImageDestinationAddImage(d, img, NULL); CGImageDestinationFinalize(d); }
    if (d) CFRelease(d);
    if (img) CGImageRelease(img);
    CGDataProviderRelease(dp); CGColorSpaceRelease(cs);
}
static void freePics(void) {
    for (int s = 0; s < 2; s++) {
        for (NSValue *v in gPics[s].allValues) { Pic *p = v.pointerValue; free(p->y); free(p->uv); free(p); }
        [gPics[s] removeAllObjects];
        atomic_store(&gErr[s], 0);
    }
}
// one case: decode gSamples both ways, compare, save pictures
static void compareCase(const char *label, NSString *tag, NSString *dir) {
    printf("== %s: %lu frames\n", label, (unsigned long)gSamples.count);
    freePics();
    BOOL sw = decodeAll(0, 60), hw = decodeAll(1, 60);
    printf("    pictures: software %lu (%d errors), hardware %lu (%d errors)\n", (unsigned long)gPics[0].count,
           atomic_load(&gErr[0]), (unsigned long)gPics[1].count, atomic_load(&gErr[1]));
    if (!sw || !hw) return;
    NSArray *keys = [gPics[0].allKeys sortedArrayUsingSelector:@selector(compare:)];
    double worstY = 0, worstUV = 0, sumY = 0, sumUV = 0; int n = 0, bad = 0, firstBad = -1, idx = 0;
    printf("    frame: Y difference / UV difference (0 = identical; above ~3 = visibly wrong) | hardware Y/U/V average vs software\n");
    for (NSNumber *k in keys) {
        Pic *a = [gPics[0][k] pointerValue], *b = [gPics[1][k] pointerValue];
        if (!b) { printf("    %3d: no hardware picture\n", idx); idx++; continue; }
        double dy = meanAbs(a->y, a->ylen, b->y, b->ylen), duv = meanAbs(a->uv, a->uvlen, b->uv, b->uvlen);
        if (dy > 3 || duv > 3) { bad++; if (firstBad < 0) firstBad = idx; }
        if (idx < 12 || idx % 10 == 0 || dy > 3 || duv > 3)
            if (idx < 12 || bad <= 12)
                printf("    %3d: %5.1f / %5.1f | Y %5.1f/%5.1f U %5.1f/%5.1f V %5.1f/%5.1f\n", idx, dy, duv,
                       meanOf(b->y, b->ylen, 0, 1), meanOf(a->y, a->ylen, 0, 1), meanOf(b->uv, b->uvlen, 0, 2),
                       meanOf(a->uv, a->uvlen, 0, 2), meanOf(b->uv, b->uvlen, 1, 2), meanOf(a->uv, a->uvlen, 1, 2));
        worstY = MAX(worstY, dy); worstUV = MAX(worstUV, duv); sumY += dy; sumUV += duv; n++;
        int want[] = { 0, 1, 10, 40 };
        for (int w = 0; w < 4; w++) if (idx == want[w])
            savePair(dir, [NSString stringWithFormat:@"vt-%@-frame%02d.png", tag, idx], a, b);
        idx++;
    }
    printf("    RESULT %s: %d frames compared, %d visibly different (first: %d), average difference Y %.1f UV %.1f, worst Y %.1f UV %.1f\n",
           label, n, bad, firstBad, n ? sumY / n : 0, n ? sumUV / n : 0, worstY, worstUV);
}
static BOOL gHevc;   // v0.70.32: makeClip makes HEVC (Main) clips
static BOOL makeClip(int W, int H, BOOL high) {
    gSamples = [NSMutableArray array];
    if (gFormat) { CFRelease(gFormat); gFormat = NULL; }
    NSDictionary *enc = @{ (id)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: @NO };
    VTCompressionSessionRef cs = NULL;
    OSStatus cst = VTCompressionSessionCreate(NULL, W, H, gHevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                              (__bridge CFDictionaryRef)enc, NULL, NULL, encoded, NULL, &cs);
    if (cst != noErr) { if (gHevc) printf("    the software HEVC encoder refused (%d)\n", (int)cst); return NO; }
    VTSessionSetProperty(cs, kVTCompressionPropertyKey_RealTime, kCFBooleanFalse);
    if (gHevc) VTSessionSetProperty(cs, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel);
    else VTSessionSetProperty(cs, kVTCompressionPropertyKey_ProfileLevel, high ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_H264_Main_AutoLevel);
    VTSessionSetProperty(cs, kVTCompressionPropertyKey_AllowFrameReordering, high ? kCFBooleanTrue : kCFBooleanFalse);
    if (high && !gHevc) VTSessionSetProperty(cs, kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC);
    VTSessionSetProperty(cs, kVTCompressionPropertyKey_MaxKeyFrameInterval, (__bridge CFTypeRef)@30);
    for (int i = 0; i < 60; i++) {
        CVPixelBufferRef pb = NULL;
        CVPixelBufferCreate(NULL, W, H, kCVPixelFormatType_32BGRA, NULL, &pb);
        CVPixelBufferLockBaseAddress(pb, 0);
        uint8_t *p = CVPixelBufferGetBaseAddress(pb); size_t bpr = CVPixelBufferGetBytesPerRow(pb);
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {   // moving shapes + fine texture: a real test for prediction
            uint8_t *q = p + y * bpr + x * 4;
            int cx = (x - i * 9) & 255, cy = (y + i * 5) & 255;
            q[0] = (uint8_t)(cx ^ cy); q[1] = (uint8_t)((x * 3 + y + i * 6) >> 2); q[2] = (uint8_t)(((x / 40 + y / 40 + i / 8) & 1) ? 220 : 40); q[3] = 255;
        }
        CVPixelBufferUnlockBaseAddress(pb, 0);
        VTCompressionSessionEncodeFrame(cs, pb, CMTimeMake(i, 30), CMTimeMake(1, 30), NULL, NULL, NULL);
        CVPixelBufferRelease(pb);
    }
    VTCompressionSessionCompleteFrames(cs, kCMTimeInvalid);
    VTCompressionSessionInvalidate(cs); CFRelease(cs);
    return gFormat && gSamples.count;
}
static BOOL loadMovie(NSString *path) {
    gSamples = [NSMutableArray array];
    if (gFormat) { CFRelease(gFormat); gFormat = NULL; }
    AVAsset *asset = [AVAsset assetWithURL:[NSURL fileURLWithPath:path]];
    AVAssetTrack *t = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!t) { printf("movie: no video track in %s\n", path.UTF8String); return NO; }
    NSError *err = nil;
    AVAssetReader *rd = [AVAssetReader assetReaderWithAsset:asset error:&err];
    AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:nil];   // compressed samples
    if (!rd || ![rd canAddOutput:out]) { printf("movie: cannot read %s\n", path.UTF8String); return NO; }
    [rd addOutput:out];
    [rd startReading];
    CMSampleBufferRef sb;
    while (gSamples.count < 60 && (sb = [out copyNextSampleBuffer])) {
        if (CMSampleBufferGetNumSamples(sb) > 0) {
            if (!gFormat) { gFormat = CMSampleBufferGetFormatDescription(sb); if (gFormat) CFRetain(gFormat); }
            [gSamples addObject:(__bridge_transfer id)sb];
        } else CFRelease(sb);
    }
    [rd cancelReading];
    if (gFormat) {
        CMVideoDimensions dm = CMVideoFormatDescriptionGetDimensions(gFormat);
        FourCharCode c = CMFormatDescriptionGetMediaSubType(gFormat);
        printf("movie: %s, %c%c%c%c %dx%d\n", path.lastPathComponent.UTF8String, (char)(c >> 24), (char)(c >> 16), (char)(c >> 8), (char)c,
               dm.width, dm.height);
    }
    return gFormat && gSamples.count;
}
static int compareMain(int argc, char **argv) {
    NSString *movie = argc > 2 && argv[2][0] ? @(argv[2]) : nil, *dir = argc > 3 ? @(argv[3]) : @".";
    gPics[0] = [NSMutableDictionary dictionary]; gPics[1] = [NSMutableDictionary dictionary];
    printf("irisxe-vtdecode --compare: software vs hardware decoding, picture by picture\n");
    if (makeClip(640, 480, NO))   compareCase("A 640x480 Main", @"A-640-main", dir);
    if (makeClip(1920, 1080, NO)) compareCase("B 1920x1080 Main", @"B-1080-main", dir);
    if (makeClip(1920, 1080, YES)) compareCase("C 1920x1080 High + B-frames", @"C-1080-high", dir);
    else printf("== C: the software encoder made no High-profile clip\n");
    if (movie && loadMovie(movie)) compareCase("D movie", @"D-movie", dir);
    fflush(stdout);
    _exit(0);
}

// ---------------------------------------------------------------- v0.70.32: --hevc [movie] [dir]
// HEVC step 1 (record only, sudo sysctl debug.irisxe_hevc=1): is a hardware HEVC decoder offered now, and decode
// HEVC clips made here (640x480 Main, 1920x1080 Main + B-frames) and the first 60 frames of [movie] if it is HEVC.
// Our driver records Apple's HEVC commands and does NOT run them, so the hardware pictures are expected to be wrong
// or missing in this step - the record is the point.
static int hevcMain(int argc, char **argv) {
    NSString *movie = argc > 2 && argv[2][0] ? @(argv[2]) : nil, *dir = argc > 3 ? @(argv[3]) : @".";
    gPics[0] = [NSMutableDictionary dictionary]; gPics[1] = [NSMutableDictionary dictionary];
    printf("irisxe-vtdecode --hevc: VTIsHardwareDecodeSupported(HEVC) = %d\n", VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC));
    CFArrayRef list = NULL;
    if (VTCopyVideoDecoderList(NULL, &list) == noErr && list) {
        for (NSDictionary *d in (__bridge NSArray *)list) {
            if ([d[(id)kVTVideoDecoderList_CodecType] unsignedIntValue] != 'hvc1') continue;
            printf("    HEVC decoder: %s (%s)%s\n", [d[(id)kVTVideoDecoderList_DisplayName] description].UTF8String,
                   [d[(id)kVTVideoDecoderList_DecoderID] description].UTF8String,
                   [d[(id)kVTVideoDecoderList_IsHardwareAccelerated] boolValue] ? " HARDWARE" : "");
        }
        CFRelease(list);
    }
    gHevc = YES;
    if (makeClip(640, 480, NO)) compareCase("H1 HEVC 640x480 Main", @"H1-hevc-640", dir);
    if (makeClip(1920, 1080, YES)) compareCase("H2 HEVC 1920x1080 Main + B-frames", @"H2-hevc-1080", dir);
    gHevc = NO;
    if (movie && loadMovie(movie)) {
        if (CMFormatDescriptionGetMediaSubType(gFormat) == 'hvc1' || CMFormatDescriptionGetMediaSubType(gFormat) == 'hev1')
            compareCase("H3 HEVC movie", @"H3-hevc-movie", dir);
        else printf("== H3: the movie is not HEVC - skipped\n");
    }
    fflush(stdout);
    _exit(0);
}

// ---------------------------------------------------------------- v0.70.7: --choice
static void noteCB(void *ref, void *src, OSStatus st, VTDecodeInfoFlags f, CVImageBufferRef img, CMTime pts, CMTime dur) {
    if (st == noErr && img) atomic_fetch_add(&gPictures, 1);
}
static void tryChoice(const char *what, NSDictionary *spec) {
    NSDictionary *out = @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) };
    VTDecompressionOutputCallbackRecord cb = { noteCB, NULL };
    VTDecompressionSessionRef ds = NULL;
    OSStatus s = VTDecompressionSessionCreate(NULL, gFormat, (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)out, &cb, &ds);
    if (s != noErr) { printf("    %-44s session refused (%d)\n", what, (int)s); return; }
    CFBooleanRef hw = NULL; CFNumberRef gid = NULL;
    VTSessionCopyProperty(ds, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, NULL, &hw);
    VTSessionCopyProperty(ds, kVTDecompressionPropertyKey_UsingGPURegistryID, NULL, &gid);
    atomic_store(&gPictures, 0);
    int n = 0;
    for (id o in gSamples) { if (n++ >= 10) break; VTDecodeInfoFlags info = 0;
        if (VTDecompressionSessionDecodeFrame(ds, (__bridge CMSampleBufferRef)o, 0, NULL, &info) != noErr) break; }
    VTDecompressionSessionWaitForAsynchronousFrames(ds);
    printf("    %-44s %s decoder, GPU id %s, %d pictures\n", what, hw == kCFBooleanTrue ? "HARDWARE" : "software",
           gid ? [[(__bridge NSNumber *)gid description] UTF8String] : "-", atomic_load(&gPictures));
    if (hw) CFRelease(hw);
    if (gid) CFRelease(gid);
    VTDecompressionSessionInvalidate(ds); CFRelease(ds);
}
static void choiceCase(const char *label, uint64_t displayGPU) {
    CMVideoDimensions dm = CMVideoFormatDescriptionGetDimensions(gFormat);
    printf("== %s (%dx%d)\n", label, dm.width, dm.height);
    tryChoice("1 no options (like most apps):", @{});
    tryChoice("2 hardware allowed (explicit):", @{ (id)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: @YES });
    if (displayGPU) {
        tryChoice("3 prefer the display's GPU:", @{ (id)kVTVideoDecoderSpecification_PreferredDecoderGPURegistryID: @(displayGPU) });
        tryChoice("4 require the display's GPU:", @{ (id)kVTVideoDecoderSpecification_RequiredDecoderGPURegistryID: @(displayGPU) });
    }
    tryChoice("5 hardware required:", @{ (id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES });
}
static long jobsRun(void) {
    FILE *f = popen("ioreg -l -w0 | grep -o '\"IrisXe-VideoDecode\" = \"[^\"]*\"' | head -1 | sed -E 's/.*jobs run ([0-9]+).*/\\1/'", "r");
    long v = -1; if (f) { if (fscanf(f, "%ld", &v) != 1) v = -1; pclose(f); }
    return v;
}
static int choiceMain(int argc, char **argv) {
    NSString *movie = argc > 2 && argv[2][0] ? @(argv[2]) : nil;
    printf("irisxe-vtdecode --choice: which decoder VideoToolbox picks\n== GPUs\n");
    for (id<MTLDevice> d in MTLCopyAllDevices())
        printf("    Metal device: %s, registry id %llu (0x%llx)%s%s\n", d.name.UTF8String, d.registryID, d.registryID,
               d.isLowPower ? ", low power" : "", d.isHeadless ? ", headless" : "");
    id<MTLDevice> disp = CGDirectDisplayCopyCurrentMetalDevice(CGMainDisplayID());
    uint64_t displayGPU = disp ? disp.registryID : 0;
    printf("    the main display's Metal device: %s, registry id %llu (0x%llx)\n", disp ? disp.name.UTF8String : "NONE", displayGPU, displayGPU);
    CFArrayRef list = NULL;
    if (VTCopyVideoDecoderList(NULL, &list) == noErr && list) {
        for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
            NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
            if ([d[(id)kVTVideoDecoderList_CodecType] unsignedIntValue] != 'avc1') continue;
            NSNumber *g = d[(id)kVTVideoDecoderList_GPURegistryID];
            printf("    H.264 decoder %s: hardware %s, GPU id %s%s\n", [[d[(id)kVTVideoDecoderList_DecoderID] description] UTF8String],
                   [[d[(id)kVTVideoDecoderList_IsHardwareAccelerated] description] UTF8String] ?: "-", g ? g.description.UTF8String : "-",
                   g && displayGPU ? (g.unsignedLongLongValue == displayGPU ? "  (= the display's GPU)" : "  (NOT the display's GPU)") : "");
        }
        CFRelease(list);
    }
    if (makeClip(640, 480, NO)) choiceCase("A 640x480 Main", displayGPU);
    if (makeClip(1920, 1080, YES)) choiceCase("C 1920x1080 High", displayGPU);
    if (movie && loadMovie(movie)) {
        choiceCase("D movie", displayGPU);
        // QuickTime's own path: AVPlayer + a video output, 4 seconds
        long j0 = jobsRun();
        AVPlayerItem *it = [AVPlayerItem playerItemWithURL:[NSURL fileURLWithPath:movie]];
        AVPlayerItemVideoOutput *vo = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:
            @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) }];
        [it addOutput:vo];
        AVPlayer *pl = [AVPlayer playerWithPlayerItem:it];
        pl.muted = YES;
        [pl play];
        int got = 0;
        for (int i = 0; i < 80; i++) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            CMTime t = [vo itemTimeForHostTime:CACurrentMediaTime()];
            if ([vo hasNewPixelBufferForItemTime:t]) { CVPixelBufferRef pb = [vo copyPixelBufferForItemTime:t itemTimeForDisplay:NULL]; if (pb) { got++; CVPixelBufferRelease(pb); } }
        }
        [pl pause];
        long j1 = jobsRun();
        printf("== AVPlayer (QuickTime's way) played the movie 4 s: %d pictures; our hardware jobs %ld -> %ld: %s\n", got, j0, j1,
               j0 >= 0 && j1 > j0 ? "HARDWARE decoder used" : "hardware decoder NOT used (software)");
    }
    fflush(stdout);
    _exit(0);
}

// ---------------------------------------------------------------- v0.70.28: --paths
// QuickTime Player decoded in software (0 hardware jobs, VTDecoderXPCService ~20% CPU) although every VideoToolbox
// session and AVPlayer + a video output picked our hardware decoder (--choice, 3 Dec). The difference must be in how
// QuickTime shows the picture. Each path plays the movie for 5 s and counts our hardware jobs:
//   1 AVPlayer + video output, 420v (as --choice)       2 AVPlayer + video output, BGRA (a converted picture)
//   3 AVPlayer + video output, no format asked          4 AVPlayerLayer in a window (how QuickTime shows video)
//   5 AVPlayerLayer, layer in a Metal-backed window (CAMetalLayer parent)
// QuickTime Player itself is played by the script (AppleScript) with the decoder log recorded.
static void pathOutput(const char *what, NSString *movie, NSDictionary *attrs) {
    long j0 = jobsRun();
    AVPlayerItem *it = [AVPlayerItem playerItemWithURL:[NSURL fileURLWithPath:movie]];
    AVPlayerItemVideoOutput *vo = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
    [it addOutput:vo];
    AVPlayer *pl = [AVPlayer playerWithPlayerItem:it];
    pl.muted = YES;
    [pl play];
    int got = 0; OSType fmt = 0;
    for (int i = 0; i < 100; i++) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        CMTime t = [vo itemTimeForHostTime:CACurrentMediaTime()];
        if ([vo hasNewPixelBufferForItemTime:t]) {
            CVPixelBufferRef pb = [vo copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
            if (pb) { got++; fmt = CVPixelBufferGetPixelFormatType(pb); CVPixelBufferRelease(pb); }
        }
    }
    [pl pause];
    long j1 = jobsRun();
    printf("    %-46s %3d pictures (%c%c%c%c), hardware jobs %ld -> %ld: %s\n", what, got,
           (fmt >> 24) & 0xFF ?: '-', (fmt >> 16) & 0xFF ?: '-', (fmt >> 8) & 0xFF ?: '-', fmt & 0xFF ?: '-', j0, j1,
           j0 >= 0 && j1 > j0 ? "HARDWARE" : "software");
    fflush(stdout);
}
static void pathLayer(const char *what, NSString *movie, BOOL metalParent) {
    long j0 = jobsRun();
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 640, 360)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.title = @"irisxe-vtdecode";
    NSView *v = w.contentView;
    v.wantsLayer = YES;
    CALayer *parent = v.layer;
    if (metalParent) {
        CAMetalLayer *ml = [CAMetalLayer layer];
        ml.device = MTLCreateSystemDefaultDevice();
        ml.frame = v.bounds;
        [v.layer addSublayer:ml];
        parent = ml;
    }
    AVPlayer *pl = [AVPlayer playerWithURL:[NSURL fileURLWithPath:movie]];
    pl.muted = YES;
    AVPlayerLayer *pll = [AVPlayerLayer playerLayerWithPlayer:pl];
    pll.frame = v.bounds;
    [parent addSublayer:pll];
    [w makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [pl play];
    for (int i = 0; i < 100; i++) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    [pl pause];
    BOOL ready = pll.readyForDisplay;
    long j1 = jobsRun();
    [w orderOut:nil];
    printf("    %-46s ready %s, hardware jobs %ld -> %ld: %s\n", what, ready ? "yes" : "no", j0, j1,
           j0 >= 0 && j1 > j0 ? "HARDWARE" : "software");
    fflush(stdout);
}
static int pathsMain(int argc, char **argv) {
    NSString *movie = argc > 2 && argv[2][0] ? @(argv[2]) : nil;
    if (!movie) { printf("--paths needs a movie file\n"); return 1; }
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp finishLaunching];
    printf("irisxe-vtdecode --paths: %s\n", movie.lastPathComponent.UTF8String);
    pathOutput("1 AVPlayer + video output, 420v:", movie,
               @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) });
    pathOutput("2 AVPlayer + video output, BGRA:", movie,
               @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA) });
    pathOutput("3 AVPlayer + video output, any format:", movie, nil);
    pathLayer("4 AVPlayerLayer in a window (QuickTime's way):", movie, NO);
    pathLayer("5 AVPlayerLayer under a Metal layer:", movie, YES);
    fflush(stdout);
    _exit(0);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "--compare")) return compareMain(argc, argv);
        if (argc > 1 && !strcmp(argv[1], "--choice")) return choiceMain(argc, argv);
        if (argc > 1 && !strcmp(argv[1], "--paths")) return pathsMain(argc, argv);    // v0.70.28
        if (argc > 1 && !strcmp(argv[1], "--hevc")) return hevcMain(argc, argv);      // v0.70.32
        int limit = argc > 1 ? atoi(argv[1]) : 20;
        if (limit < 3) limit = 3;
        printf("irisxe-vtdecode: VTIsHardwareDecodeSupported(H.264) = %d, (HEVC) = %d\n",
               VTIsHardwareDecodeSupported(kCMVideoCodecType_H264), VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC));
        // v0.68.3: every decoder VideoToolbox lists on this boot (a hardware decoder whose IORegistry dependency is not
        // met is left out of this list - round 42: plug-in decoders name an IORegistryRequiredKey, e.g. IOGVAXDecode)
        CFArrayRef list = NULL;
        if (VTCopyVideoDecoderList(NULL, &list) == noErr && list) {
            printf("decoders listed: %ld\n", (long)CFArrayGetCount(list));
            for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
                NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
                NSNumber *ct = d[(id)kVTVideoDecoderList_CodecType];
                uint32_t c = ct.unsignedIntValue;
                printf("  %c%c%c%c  %-55s %-40s hw %s gpu %s\n", (char)(c >> 24), (char)(c >> 16), (char)(c >> 8), (char)c,
                       [[d[(id)kVTVideoDecoderList_DecoderID] description] UTF8String] ?: "?",
                       [[d[(id)kVTVideoDecoderList_DisplayName] description] UTF8String] ?: "?",
                       [[d[(id)kVTVideoDecoderList_IsHardwareAccelerated] description] UTF8String] ?: "-",
                       [[d[(id)kVTVideoDecoderList_GPURegistryID] description] UTF8String] ?: "-");
            }
            CFRelease(list);
        } else printf("decoders listed: (VTCopyVideoDecoderList failed)\n");
        // 1. a clip, made with the software encoder
        gSamples = [NSMutableArray array];
        const int W = 640, H = 480, N = 30;
        NSDictionary *enc = @{ (id)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: @NO };
        VTCompressionSessionRef cs = NULL;
        OSStatus st = VTCompressionSessionCreate(NULL, W, H, kCMVideoCodecType_H264, (__bridge CFDictionaryRef)enc, NULL, NULL,
                                                 encoded, NULL, &cs);
        if (st != noErr) { printf("software H.264 encoder: error %d\n", (int)st); return 1; }
        VTSessionSetProperty(cs, kVTCompressionPropertyKey_RealTime, kCFBooleanFalse);
        VTSessionSetProperty(cs, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel);
        VTSessionSetProperty(cs, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
        for (int i = 0; i < N; i++) {
            CVPixelBufferRef pb = NULL;
            CVPixelBufferCreate(NULL, W, H, kCVPixelFormatType_32BGRA, NULL, &pb);
            CVPixelBufferLockBaseAddress(pb, 0);
            uint8_t *p = CVPixelBufferGetBaseAddress(pb); size_t bpr = CVPixelBufferGetBytesPerRow(pb);
            for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
                uint8_t *q = p + y * bpr + x * 4;
                q[0] = (uint8_t)(x + i * 8); q[1] = (uint8_t)(y + i * 4); q[2] = (uint8_t)((x ^ y) + i * 2); q[3] = 255;
            }
            CVPixelBufferUnlockBaseAddress(pb, 0);
            VTCompressionSessionEncodeFrame(cs, pb, CMTimeMake(i, 30), CMTimeMake(1, 30), NULL, NULL, NULL);
            CVPixelBufferRelease(pb);
        }
        VTCompressionSessionCompleteFrames(cs, kCMTimeInvalid);
        VTCompressionSessionInvalidate(cs); CFRelease(cs);
        printf("clip: %lu H.264 frames (software encoder)\n", (unsigned long)gSamples.count);
        if (!gFormat || !gSamples.count) return 1;
        // 2. decode with the hardware decoder required (on a second thread: a stuck driver must not hang this tool)
        __block int sessionStatus = 1;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *spec = @{ (id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES };
            NSDictionary *out = @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) };
            VTDecompressionOutputCallbackRecord cb = { decoded, NULL };
            VTDecompressionSessionRef ds = NULL;
            OSStatus s = VTDecompressionSessionCreate(NULL, gFormat, (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)out, &cb, &ds);
            sessionStatus = s;
            printf("hardware decoder session: %s (%d)\n", s == noErr ? "OPENED" : "refused", (int)s);
            if (s == noErr) {
                CFBooleanRef hw = NULL;
                VTSessionCopyProperty(ds, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, NULL, &hw);
                printf("  using hardware decoder: %s\n", hw == kCFBooleanTrue ? "yes" : "no / unknown");
                if (hw) CFRelease(hw);
                for (id o in gSamples) {
                    VTDecodeInfoFlags info = 0;
                    OSStatus d = VTDecompressionSessionDecodeFrame(ds, (__bridge CMSampleBufferRef)o, 0, NULL, &info);
                    if (d != noErr) { printf("  DecodeFrame returned %d\n", (int)d); break; }
                }
                VTDecompressionSessionWaitForAsynchronousFrames(ds);
                VTDecompressionSessionInvalidate(ds); CFRelease(ds);
            }
            dispatch_semaphore_signal(done);
        });
        long r = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)limit * NSEC_PER_SEC));
        printf("result: %s - %d of %lu frames came back, %d with errors, %d pictures\n",
               r ? "TIMED OUT (the decoder did not finish)" : "finished", atomic_load(&gDecoded), (unsigned long)gSamples.count,
               atomic_load(&gDecodeErrors), atomic_load(&gPictures));
        fflush(stdout);
        _exit(sessionStatus == noErr && !r && atomic_load(&gPictures) ? 0 : 2);
    }
}
