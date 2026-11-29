// i90-intel-argument-buffer-field-select: a fragment function that picks one of two fields of a uniform block an
// argument buffer points to must compile and read the field it picked. The front end loads through a select of the two
// field addresses, which on Ivy Bridge (the uniform block a hidden buffer, MetalOldCompat item 47) failed to compile in
// iCBE: RetroArch's pixel_transparency shaders. Fix: IntelTextureAtomics INTEL_BUFFER_SELECT_FIX (loads of both fields).
// Checks: with a texture and sampler in the argument buffer too, and the pick made on a sampled value, the left half of
// the target reads one field and the right half the other. Argument: GPU name.
#import "repro.h"

enum { Width = 16 };
typedef struct { float colorMix, whiteMix, threshold; } Params;
static NSString *const src = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct Params { float colorMix; float whiteMix; float threshold; };\n"
    "struct Set0 { constant void *pad [[id(0)]]; constant Params *global [[id(1)]]; texture2d<float> tex [[id(2)]]; sampler smp [[id(3)]]; };\n"
    "struct VOut { float4 position [[position]]; float2 uv; };\n"
    "vertex VOut v(uint id [[vertex_id]]) {\n"
    "  float2 uv = float2((id << 1) & 2, id & 2);\n"
    "  VOut o; o.position = float4(uv * 2 - 1, 0, 1); o.uv = uv; return o; }\n"
    "fragment float4 f(VOut in [[stage_in]], constant Set0 &s0 [[buffer(0)]]) {\n"
    "  constant Params &global = *s0.global;\n"
    "  float4 c = s0.tex.sample(s0.smp, in.uv);\n"
    "  float mixed;\n"  // as SPIRV-Cross writes pixel_transparency's grid_mix
    "  if (c.r > global.threshold) { mixed = global.whiteMix; } else { mixed = global.colorMix; }\n"
    "  return float4(mixed, 0, 0, 1); }\n";

static MTLArgumentDescriptor *argument(MTLDataType type, NSUInteger index) {
    MTLArgumentDescriptor *d = [MTLArgumentDescriptor argumentDescriptor];
    d.dataType = type;
    d.index = index;
    d.access = MTLBindingAccessReadOnly;
    if (type == MTLDataTypeTexture) d.textureType = MTLTextureType2D;
    return d;
}

int main(int argc, char **argv) { @autoreleasepool {
    const char *bug = "i90-intel-argument-buffer-field-select";
    id<MTLDevice> dev = reproDevice(argc, argv, "Intel");
    if (!dev) return SKIP(bug, "no such GPU");
    const char *name = dev.name.UTF8String;
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:[reproUniqueComment() stringByAppendingString:src] options:nil error:&err];
    if (!lib) return FAIL(bug, "compile: %s", err.localizedDescription.UTF8String);
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"v"];
    pd.fragmentFunction = [lib newFunctionWithName:@"f"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatR32Float;
    id<MTLRenderPipelineState> ps = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!ps) return FAIL(bug, "%s: pipeline: %s", name, err.localizedDescription.UTF8String);

    const Params params = {0.25f, 0.75f, 0.5f};
    id<MTLBuffer> paramsBuffer = [dev newBufferWithBytes:&params length:sizeof params options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:Width height:1 mipmapped:NO];
    id<MTLTexture> source = [dev newTextureWithDescriptor:sd];
    uint8_t texels[Width];
    for (int x = 0; x < Width; x++) texels[x] = x < Width / 2 ? 0 : 255;  // left dark, right bright
    [source replaceRegion:MTLRegionMake2D(0, 0, Width, 1) mipmapLevel:0 withBytes:texels bytesPerRow:Width];
    MTLSamplerDescriptor *samplerDescriptor = [MTLSamplerDescriptor new];
    samplerDescriptor.supportArgumentBuffers = YES;
    id<MTLSamplerState> sampler = [dev newSamplerStateWithDescriptor:samplerDescriptor];
    id<MTLArgumentEncoder> encoder = [dev newArgumentEncoderWithArguments:@[argument(MTLDataTypePointer, 0), argument(MTLDataTypePointer, 1),
                                                                            argument(MTLDataTypeTexture, 2), argument(MTLDataTypeSampler, 3)]];
    if (!encoder) return FAIL(bug, "%s: no argument encoder", name);
    id<MTLBuffer> arguments = [dev newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared];
    [encoder setArgumentBuffer:arguments offset:0];
    [encoder setBuffer:paramsBuffer offset:0 atIndex:1];
    [encoder setTexture:source atIndex:2];
    [encoder setSamplerState:sampler atIndex:3];

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:Width height:1 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModeManaged;
    id<MTLTexture> target = [dev newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(-1, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:pass];
    [re setRenderPipelineState:ps];
    [re setFragmentBuffer:arguments offset:0 atIndex:0];
    [re useResource:paramsBuffer usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    [re useResource:source usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [re endEncoding];
    id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
    [be synchronizeResource:target];
    [be endEncoding];
    if (!reproRun(cb)) return FAIL(bug, "%s: the draw failed", name);
    float pixels[Width];
    [target getBytes:pixels bytesPerRow:sizeof pixels fromRegion:MTLRegionMake2D(0, 0, Width, 1) mipmapLevel:0];
    for (int x = 0; x < Width; x++) {
        const float want = x < Width / 2 ? params.colorMix : params.whiteMix;
        if (pixels[x] != want)
            return FAIL(bug, "%s: pixel %d read %.3f, want %.3f (left half, on dark texels, the first field; right half the second)", name, x, pixels[x], want);
    }
    return PASS(bug, "%s: a fragment function picking one of two fields of an argument buffer's uniform block by a sampled value compiles and reads it", name);
}}
