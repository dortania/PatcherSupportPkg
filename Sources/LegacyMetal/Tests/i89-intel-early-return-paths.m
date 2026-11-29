// i89-intel-early-return-paths: a fragment function that inlines a helper returning from deep in nested branches several
// times must compile in time and draw right. The Ivy Bridge plugin's IGIL emitter makes every block more than one branch
// reaches a subroutine called from each path, and the paths of the inlined copies multiply: RetroArch's cleanEdge took
// minutes to build and its first draw hung the GPU. Fix: IntelTextureAtomics INTEL_STRUCTURIZE_FIX (StructurizeCFG).
// Checks: eight inlined copies (I89_COPIES=n, up to 8; 16 escapes on one path, the fix's threshold) of a helper with
// eleven returns build in 60 s and draw what the CPU computes, on a 16x16 target. Argument: GPU name.
#import "repro.h"

enum { Side = 16 };

// The helper, as Metal source and as C for the reference: each arm does more work than INTEL_BRANCH_CHAIN_FIX folds.
#define I89_HELPERS \
    static float heavy(float a, float b, float c) { \
        float s = a * a + b * b + c * c + 1.0f; \
        float t = sqrt(s) * (a - b) + sqrt(s + a * c) * (b - c) + sqrt(s + b * b) * (c - a); \
        return t / (s + sqrt(s + t * t)); \
    } \
    static float slice(float x, float y, float a, float b, float c, float d) { \
        if (x > 0.0f) { \
            if (y > 0.5f) { \
                if (a > b) return heavy(a, b, x); \
                if (c > d) return heavy(c, y, d) + 0.5f; \
            } else if (y < -0.5f) { \
                if (a + c > b + d) return heavy(b, x, y) + 1.0f; \
                if (d > 0.7f) return heavy(d, c, a) + 1.5f; \
            } \
            if (x > 0.5f && a * d > b * c) return heavy(x, a, d) + 2.0f; \
        } else { \
            if (y > 0.25f) { \
                if (b > c) return heavy(b, c, y) + 2.5f; \
                if (a < 0.2f) return heavy(a, x, b) + 3.0f; \
            } \
            if (x < -0.5f) { \
                if (c > a) return heavy(c, a, x) + 3.5f; \
                if (d < b) return heavy(y, d, b) + 4.0f; \
            } \
        } \
        if (y > 0.75f) return heavy(x, y, a) + 4.5f; \
        return -1.0f; \
    }
#define I89_TEXT2(...) #__VA_ARGS__
#define I89_TEXT(...) I89_TEXT2(__VA_ARGS__)
static const char *const kHelpers = I89_TEXT(I89_HELPERS);  // before sqrt means sqrtf below
#define sqrt sqrtf
I89_HELPERS
#undef sqrt

enum { MaxCopies = 8 };
static const float kInputs[4] = {0.62f, 0.31f, 0.83f, 0.17f};
// copy i of the helper reads (x a + y b, y c - x d): multiples of 1/64 at pixel centres, exact on both sides, so every
// branch goes the same way on the GPU and the CPU
static const float kA[MaxCopies] = {1, 0, -1, 0.5f, 1, -0.5f, 0.75f, 0.25f}, kB[MaxCopies] = {0, 1, 0, 0.5f, -1, 0.75f, 0.25f, -0.75f};
static const float kC[MaxCopies] = {1, 0, -1, 1, 0.5f, 1, -0.5f, 1}, kD[MaxCopies] = {0, -1, 0, 0.5f, 1, -0.25f, 0.75f, 0.5f};

static float expected(float x, float y, int copies) {
    const float *k = kInputs;
    float r = 0.5f;
    for (int i = 0; i < copies; i++) {
        float s = slice(x * kA[i] + y * kB[i], y * kC[i] - x * kD[i], k[i % 4], k[(i + 1) % 4], k[(i + 2) % 4], k[(i + 3) % 4]);
        if (s >= 0.0f) r = s;
    }
    return r;
}

static NSString *fragmentSource(int copies) {
    static const char *const kLanes = "xyzw";
    NSMutableString *body = [NSMutableString stringWithString:@"  float x = in.p.x, y = in.p.y, r = 0.5;\n"];
    for (int i = 0; i < copies; i++)
        [body appendFormat:@"  { float s = slice(x * %g + y * %g, y * %g - x * %g, k.%c, k.%c, k.%c, k.%c); if (s >= 0) r = s; }\n", kA[i],
                           kB[i], kC[i], kD[i], kLanes[i % 4], kLanes[(i + 1) % 4], kLanes[(i + 2) % 4], kLanes[(i + 3) % 4]];
    return [NSString stringWithFormat:@"fragment float4 f(VOut in [[stage_in]], constant float4 &k [[buffer(0)]]) {\n%@  return float4(r, 0, 0, 1); }\n", body];
}

int main(int argc, char **argv) { @autoreleasepool {
    const char *bug = "i89-intel-early-return-paths";
    id<MTLDevice> dev = reproDevice(argc, argv, "Intel");
    if (!dev) return SKIP(bug, "no such GPU");
    const char *name = dev.name.UTF8String;
    int copies = getenv("I89_COPIES") ? atoi(getenv("I89_COPIES")) : MaxCopies;
    if (copies < 1 || copies > MaxCopies) copies = MaxCopies;
    NSString *src = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n%s\n"
        "struct VOut { float4 position [[position]]; float2 p; };\n"
        "vertex VOut v(uint id [[vertex_id]]) {\n"
        "  float2 uv = float2((id << 1) & 2, id & 2);\n"
        "  VOut o; o.position = float4(uv * 2 - 1, 0, 1); o.p = uv * 2 - 1; return o; }\n%@%@",
        kHelpers, fragmentSource(copies), reproUniqueComment()];
    MTLCompileOptions *options = [MTLCompileOptions new];
    options.fastMathEnabled = NO;  // the C reference's sqrt and divisions
    NSError *error = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:options error:&error];
    if (!lib) return FAIL(bug, "%s: no library: %s", name, error.localizedDescription.UTF8String);
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"v"];
    pd.fragmentFunction = [lib newFunctionWithName:@"f"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    __block id<MTLRenderPipelineState> ps = nil;
    __block NSError *buildError = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSDate *start = [NSDate date];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{  // with a time limit, as i12
        NSError *e = nil;
        ps = [dev newRenderPipelineStateWithDescriptor:pd error:&e];
        buildError = e;
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)))
        return FAIL(bug, "%s: the pipeline of %d inlined copies didn't build in 60 s", name, copies);
    const double seconds = -start.timeIntervalSinceNow;
    if (!ps) return FAIL(bug, "%s: no pipeline: %s", name, buildError.localizedDescription.UTF8String);

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:Side height:Side mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModeManaged;
    id<MTLTexture> target = [dev newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(-9, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:pass];
    [re setRenderPipelineState:ps];
    [re setFragmentBytes:kInputs length:sizeof kInputs atIndex:0];
    [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [re endEncoding];
    id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
    [be synchronizeResource:target];
    [be endEncoding];
    if (!reproRun(cb)) return FAIL(bug, "%s: the draw failed: %s", name, cb.error.localizedDescription.UTF8String ?: "?");

    float pixels[Side * Side * 4];
    [target getBytes:pixels bytesPerRow:Side * 16 fromRegion:MTLRegionMake2D(0, 0, Side, Side) mipmapLevel:0];
    int wrong = 0, firstX = 0, firstY = 0;
    float got = 0, want = 0;
    for (int py = 0; py < Side; py++)
        for (int px = 0; px < Side; px++) {
            // pixel centers: the vertex function's p runs from -1 at the left/top... as Metal's NDC, y up
            const float x = (px + 0.5f) / Side * 2 - 1, y = 1 - (py + 0.5f) / Side * 2;
            const float g = pixels[(py * Side + px) * 4], w = expected(x, y, copies);
            if (fabsf(g - w) > 1e-4f * (1 + fabsf(w)) && !wrong++) firstX = px, firstY = py, got = g, want = w;
        }
    if (wrong)
        return FAIL(bug, "%s: %d of %d pixels wrong; (%d, %d) is %.5f, want %.5f", name, wrong, Side * Side, firstX, firstY, got, want);
    return PASS(bug, "%s: %d inlined copies of a helper with eleven early returns build in %.1f s and draw what the CPU computes",
                name, copies, seconds);
}}
