// i91-intel-swap-loop-reload: a kernel that swaps two threadgroup words in a loop through two pointers that may alias
// must leave both words right. The back end unrolled the loop and gave the second pass's load of *sa the first pass's
// value, though the first pass had stored to *sa since: wrong on the threads whose two pointers differ. Fix:
// IntelTextureAtomics INTEL_STALE_RELOAD_FIX (i87, which now follows each address from its last load).
// Checks: the fuzz kernel (mslfuzz2.py ALIAS=1 seed 7240; a hand-trimmed one no longer reproduces it) against the CPU
// reference (cpuref.py), 256 threads. Argument: GPU name (default: Intel).
#import "repro.h"

static NSString *const src = @
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void k(device const uint *in [[buffer(0)]], device uint *out [[buffer(1)]],\n"
    "              uint t [[thread_position_in_grid]], uint l [[thread_position_in_threadgroup]]) {\n"
    "    threadgroup uint tg[64];\n"
    "    threadgroup uchar tc[64];\n"
    "    threadgroup atomic_uint ta;\n"
    "    if (l == 0) atomic_store_explicit(&ta, 0u, memory_order_relaxed);\n"
    "    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
    "    uint p[8];\n"
    "    for (uint j = 0; j < 8u; j++) p[j] = in[(t * 4u + (j & 3u))] + j;\n"
    "    uchar pc[8];\n"
    "    for (uint j = 0; j < 8u; j++) pc[j] = uchar(in[(t * 4u + (j & 3u))] >> j);\n"
    "    uint v0 = in[(t * 4u + 0u)] * 1u + t;\n"
    "    uint v1 = in[(t * 4u + 1u)] * 3u + t;\n"
    "    uint v2 = in[(t * 4u + 2u)] * 5u + t;\n"
    "    uint v3 = in[(t * 4u + 3u)] * 7u + t;\n"
    "    uint v4 = in[(t * 4u + 0u)] * 9u + t;\n"
    "    uint v5 = in[(t * 4u + 1u)] * 11u + t;\n"
    "    device uint *da = out + (t * 8u + 6u + (in[(t * 4u + 2u)] & 1u));\n"
    "    device uint *db = out + (t * 8u + 6u + ((in[(t * 4u + 3u)] >> 1u) & 1u));\n"
    "    out[t * 8u + 6u] = in[(t * 4u + 0u)] ^ 0x9e3779b9u; out[t * 8u + 7u] = in[(t * 4u + 1u)] + 0x7f4a7c15u;\n"
    "    threadgroup uint ts[128];\n"
    "    threadgroup uint *sa = ts + (l * 2u + (in[(t * 4u + 1u)] & 1u));\n"
    "    threadgroup uint *sb = ts + (l * 2u + ((in[(t * 4u + 2u)] >> 2u) & 1u));\n"
    "    ts[l * 2u] = in[(t * 4u + 3u)] * 3u; ts[l * 2u + 1u] = in[(t * 4u + 0u)] ^ t;\n"
    "    pc[(max3((117u / (v3 | 1u)), v2, in[(t * 4u + 0u)])) & 7u] = (uchar)(insert_bits((in[(t * 4u + 1u)] << ((v3 ^ t) & 31u)), (~v2), (uint)(((v2 ^ t) | v3) & 15u), (uint)(((in[(t * 4u + 1u)] % (v4 | 1u))) & 15u)));\n"
    "    v4 ^= p[((uint)(max((int)(max(v1, 1u)), (int)(((int)((v3 ^ t)) < (int)((v0 ^ t)) ? (v1 ^ t) : 65536u))))) & 7u];\n"
    "    v2 = (uint)(select((int)((((((v2 ^ t) & 1u) != 0u ? in[(t * 4u + 2u)] : 233u) & 1u) != 0u ? in[(t * 4u + 3u)] : min(in[(t * 4u + 3u)], in[(t * 4u + 2u)]))), (int)((((uint)((int)((char)(v2))) ^ 2271607881u) > ((uint)((int)((char)(in[(t * 4u + 3u)]))) ^ 76u) ? hadd(256u, (v5 ^ t)) : (~(v2 ^ t)))), (v0 & 2u) != 0u));\n"
    "    v4 = (uint)((uchar)((uint)((int)(insert_bits(4294967295u, (v4 ^ t), (uint)(v5 & 15u), (uint)(3776838739u & 15u))) >> (int)(((in[(t * 4u + 3u)] % (v1 | 1u))) & 31u))) - (uchar)(((~v1) >> (subsat(in[(t * 4u + 3u)], v1) & 31u))));\n"
    "    *db = (uint)((int)(popcount((v5 ^ t))) % (int)((min(1883710490u, 3511450055u) | 1u) & 0x7fffffffu)); *da += ((uint)((int)((v2 ^ t)) % (int)((in[(t * 4u + 2u)] | 1u) & 0x7fffffffu)) / ((uint)(-(int)(v2 & 0x7fffffffu)) | 1u)); v2 += *db * 202u;\n"
    "    v2 ^= (((v0 <= 2287330590u ? 2134783824u : (v3 ^ t)) / ((~(v0 ^ t)) | 1u)) ^ (uint)((char)(mulhi(in[(t * 4u + 0u)], in[(t * 4u + 3u)]))));\n"
    "    p[((uint)(select((int)((uint)((int)(4288902050u) >> (int)(v4 & 31u))), (int)((uint)(!(v0 > 3913653477u))), (219u & 2u) != 0u))) & 7u] = (uint)((char)((v4 + 31u)));\n"
    "    for (uint i0 = 0; i0 < 1u; i0++) {\n"
    "        v1 += i0 * 6u;\n"
    "        atomic_fetch_add_explicit(&ta, (((int)(hadd(v5, 2147483647u)) < (int)(mulhi(256u, v4)) ? ((222600702u % (211958378u | 1u))) : ((uint)((ushort)(in[(t * 4u + 2u)])) * (uint)((ushort)((v5 ^ t)))))) & 255u, memory_order_relaxed);\n"
    "        v4 += (uint)((int)(reverse_bits((~v3))) >> (int)(max((v0 != in[(t * 4u + 0u)] ? (v0 ^ t) : v1), v3) & 31u));\n"
    "    }\n"
    "    v5 = hadd(insert_bits(in[(t * 4u + 0u)], (uint)((uchar)((v1 ^ t)) >> (in[(t * 4u + 1u)] & 7u)), (uint)(insert_bits(in[(t * 4u + 1u)], 31u, (uint)(v0 & 15u), (uint)((v5 ^ t) & 15u)) & 15u), (uint)(((int)((v3 ^ t)) < (int)(757570079u) ? v0 : (v0 ^ t)) & 15u)), ((uint)((ushort)((uint)((int)(in[(t * 4u + 0u)]) % (int)((in[(t * 4u + 0u)] | 1u) & 0x7fffffffu)))) * (uint)((ushort)(in[(t * 4u + 1u)]))));\n"
    "    for (uint i0 = 0; i0 < 3u; i0++) {\n"
    "        v1 += i0 * 7u;\n"
    "        v0 -= (uint)((short)((((uint)((ushort)(in[(t * 4u + 2u)]) + (ushort)(in[(t * 4u + 0u)])) & 1u) != 0u ? popcount(in[(t * 4u + 2u)]) : (uint)(-(int)(137u & 0x7fffffffu)))));\n"
    "        { uint s = *sb; *sb = *sa; *sa = s; }\n"
    "    }\n"
    "    *sb -= (uint)((int)(((int)(in[(t * 4u + 0u)]) <= (int)(150u) ? in[(t * 4u + 3u)] : (v0 ^ t))) / (int)(((uint)(!(32u > v4)) | 1u) & 0x7fffffffu));\n"
    "    { tc[l] = (uchar)(max((uint)(pc[(v2) & 7u]), extract_bits(244u, (uint)(in[(t * 4u + 1u)] & 15u), (uint)((v2 ^ t) & 15u)))); threadgroup_barrier(mem_flags::mem_threadgroup); v5 += (uint)(tc[(v0) & 63u]) * 45u; threadgroup_barrier(mem_flags::mem_threadgroup); }\n"
    "    { tc[l] = (uchar)((((in[(t * 4u + 0u)] % (109u | 1u))) == v2 ? clz(v0) : (v5 / ((v1 ^ t) | 1u)))); threadgroup_barrier(mem_flags::mem_threadgroup); v3 += (uint)(tc[(rotate(insert_bits(16u, in[(t * 4u + 2u)], (uint)(in[(t * 4u + 3u)] & 15u), (uint)(in[(t * 4u + 2u)] & 15u)), v0)) & 63u]) * 61u; threadgroup_barrier(mem_flags::mem_threadgroup); }\n"
    "    v0 = (uint)(select((int)(mulhi(addsat(v4, in[(t * 4u + 1u)]), (uint)((int)(in[(t * 4u + 2u)]) % (int)((in[(t * 4u + 3u)] | 1u) & 0x7fffffffu)))), (int)(rotate(2147483647u, in[(t * 4u + 3u)])), ((uint)(select((int)(((int)(2147483648u) >= (int)(v2) ? (v0 ^ t) : v0)), (int)((uint)((ushort)(in[(t * 4u + 1u)]) >> (in[(t * 4u + 0u)] & 7u))), ((uint)((bool)(v4 & 241826663u)) & 2u) != 0u)) & 2u) != 0u));\n"
    "    { uint4 w = uint4(madhi(mulhi((v0 ^ t), 32u), in[(t * 4u + 0u)], (uint)((short)(in[(t * 4u + 0u)]))), v0, (((uint)((int)(67u) % (int)((v2 | 1u) & 0x7fffffffu)) & 1u) != 0u ? ((in[(t * 4u + 1u)] % (189u | 1u))) : (uint)((int)(v1) % (int)((508820681u | 1u) & 0x7fffffffu))), v1); w[((~((int)(v0) >= (int)(2u) ? v4 : 128254398u))) & 3u] = ((uint)(-(int)(in[(t * 4u + 0u)] & 0x7fffffffu)) > (v5 ^ t) ? min3(in[(t * 4u + 3u)], 116u, (v3 ^ t)) : (in[(t * 4u + 0u)] > 1505883599u ? in[(t * 4u + 1u)] : v0)); v2 += w[((uint)(!(subsat(v3, in[(t * 4u + 1u)]) > (uint)((uchar)(30u) >> ((v3 ^ t) & 7u))))) & 3u] ^ (w.y << 1u) ^ w.w; }\n"
    "    p[(369214239u) & 7u] = v5;\n"
    "    v3 = (v3 ^ t);\n"
    "    (*db)++;\n"
    "    (*sb)++; (*sa)++; v1 ^= *sb;\n"
    "    v5 -= (v1 ^ t);\n"
    "    { tg[l] = (~(uint)((bool)(in[(t * 4u + 3u)] & v0))); threadgroup_barrier(mem_flags::mem_threadgroup); v3 += tg[(median3(207u, (uint)(max((int)(v2), (int)((v0 ^ t)))), (uint)(select((int)(v4), (int)(v4), (v5 & 2u) != 0u)))) & 63u]; threadgroup_barrier(mem_flags::mem_threadgroup); }\n"
    "    p[(max((uint)((int)(v0) % (int)((255u | 1u) & 0x7fffffffu)), ((int)((v4 ^ t)) >= (int)(2u) ? (v4 ^ t) : 255u))) & 7u] = (uint)(pc[(((v2 ^ t) / ((v1 ^ t) | 1u))) & 7u]);\n"
    "    { uint n0 = 0u; while (n0 < 8u) { n0++;\n"
    "        *da = (uint)((int)((uint)(-(int)(65536u & 0x7fffffffu))) % (int)(((uint)((bool)(in[(t * 4u + 2u)] & in[(t * 4u + 1u)])) | 1u) & 0x7fffffffu));\n"
    "        v3 += 1662017457u;\n"
    "        if ((((uint)(!(ctz((v3 ^ t)) > ((uint)((ushort)(in[(t * 4u + 3u)])) * (uint)((ushort)(in[(t * 4u + 1u)])))))) & 3u) == 0u) break; } v4 += n0; }\n"
    "    v3 = ((uint)((ushort)(((int)((uint)((ushort)(3760311076u) | (ushort)(in[(t * 4u + 1u)]))) > (int)((uint)((int)(v4) >> (int)((v2 ^ t) & 31u))) ? (uint)((int)(2147483648u) / (int)(((v1 ^ t) | 1u) & 0x7fffffffu)) : ((uint)((ushort)(in[(t * 4u + 2u)])) * (uint)((ushort)(v4)))))) * (uint)((ushort)((uint)((ushort)((uint)((int)(65535u) % (int)((116u | 1u) & 0x7fffffffu))) | (ushort)(min(in[(t * 4u + 0u)], 31u))))));\n"
    "    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
    "    v4 ^= out[t * 8u + 6u]; v5 ^= out[t * 8u + 7u] * 3u;\n"
    "    v3 ^= ts[l * 2u] ^ (ts[l * 2u + 1u] << 1u);\n"
    "    out[t * 8u + 0u] = v0;\n"
    "    out[t * 8u + 1u] = v1;\n"
    "    out[t * 8u + 2u] = v2;\n"
    "    out[t * 8u + 3u] = v3;\n"
    "    out[t * 8u + 4u] = v4;\n"
    "    out[t * 8u + 5u] = v5;\n"
    "    out[t * 8u + 6u] = p[0] ^ p[1] ^ p[2] ^ p[3] ^ p[4] ^ p[5] ^ p[6] ^ p[7] ^ (uint(pc[0]) | (uint(pc[1]) << 8u) | (uint(pc[2]) << 16u) | (uint(pc[3]) << 24u)) ^ (uint(pc[4]) * 3u + uint(pc[5]) * 5u + uint(pc[6]) * 7u + uint(pc[7]) * 11u);\n"
    "    out[t * 8u + 7u] = atomic_load_explicit(&ta, memory_order_relaxed);\n"
    "}\n";

// FNV-1a of each thread's 8 words (bytes in little-endian order), from cpuref.py's output for this kernel and input seed 1
static const uint32_t want[256] = {
    0x4843ff16u, 0x8e4165beu, 0x0ec4eaa9u, 0xc4f2db0du, 0xefee160au, 0x8e942c9bu, 0xfcefe02au, 0x839c82c5u,
    0x6ed5b506u, 0x6cb4e516u, 0xf024dde8u, 0x924ebec2u, 0x4cac073eu, 0x8b8d0980u, 0xd6d88641u, 0xd028f967u,
    0xae82e744u, 0x217ef7f1u, 0xe038e94du, 0x3759f88bu, 0x3533eae0u, 0xfa5cd30au, 0x03b61203u, 0x15afc21du,
    0x30401ab0u, 0x2f4c7b86u, 0x7dae96c4u, 0x63933115u, 0x5967dc0bu, 0xb0e6e799u, 0xd3bfe427u, 0xa629c844u,
    0x9b6a67e5u, 0x9ccffe39u, 0xf8231291u, 0xfce5e230u, 0xb8aa1ad5u, 0x09c8df9du, 0xdaea0917u, 0x8fb156ceu,
    0x60d448acu, 0x4b2f8627u, 0x3c672a91u, 0xaea6d30bu, 0x800a28b4u, 0x420c7932u, 0xfa1bb287u, 0x829b650fu,
    0xae53e919u, 0x1ef60252u, 0x863c11b7u, 0xd6d5c6abu, 0x8bce8d4bu, 0x4acca0e8u, 0x243734f1u, 0x41d7cef4u,
    0xbf24cdceu, 0x791426d6u, 0x6549600cu, 0xb9f5a134u, 0x36276000u, 0xfdeb1f78u, 0xe95c7a58u, 0x4bf5166du,
    0xa49f04f9u, 0x8734f751u, 0xd0e08a65u, 0x5361d0d5u, 0xb7cd1a61u, 0xa18aaa64u, 0x1120fb0eu, 0x042c4fcau,
    0xa8d71e4du, 0xdb20e4f1u, 0xf71ac221u, 0x6d573feau, 0xf9c384bdu, 0xa60078ddu, 0x4da15bb6u, 0xcc9e3006u,
    0x298d59cbu, 0xe39b4e76u, 0x7548f810u, 0x6161ffb6u, 0xf0bf4d76u, 0x2d361968u, 0x60cbed04u, 0x4c7c214cu,
    0x44226920u, 0x9d217db6u, 0xc6d0de99u, 0x95093ab1u, 0x5145eb1du, 0x24965b3eu, 0x0e31cab8u, 0x295e842du,
    0x8f07aa69u, 0x8190481du, 0x91ae8734u, 0x1cbfd8a2u, 0x0639e80cu, 0x1125b82cu, 0xc3e0cbacu, 0x6a619e6bu,
    0xe35a963fu, 0xc482f005u, 0x4928651eu, 0x595c96cau, 0xccfa5df0u, 0x7bfd77d3u, 0x542e0e93u, 0xe54b0e4eu,
    0xa85c6242u, 0xbd52c49du, 0x5cc240c7u, 0x4d123e4fu, 0x6d0b7940u, 0x1537b77du, 0xb8b8c701u, 0x38f7ac67u,
    0xd240518bu, 0x72820992u, 0xff7a5361u, 0x14c2bab7u, 0x1e334896u, 0xe45b5046u, 0xa2fd24eau, 0xc56919b6u,
    0xb11d3e8bu, 0xd2abb7f7u, 0xf08ea8f4u, 0x0a319fdeu, 0xef12f55bu, 0x06607351u, 0x7fff71d5u, 0x6e2b3aa8u,
    0x4a8c0657u, 0xec07b1f5u, 0x6e440eefu, 0x81e5ff77u, 0xd5ace26fu, 0x16bea9dau, 0xbb05a503u, 0xfd8572d1u,
    0x7802692au, 0xea92eebau, 0xd18e4e84u, 0xda6da966u, 0x4804c3ccu, 0xf86e1a03u, 0x184d2b8eu, 0xc794afaau,
    0x935f64cbu, 0xad15b60du, 0x34cbd79cu, 0xf4f2ec8cu, 0x39e2b989u, 0xd47bbdadu, 0xce611437u, 0xdc3f3580u,
    0xe6dd9969u, 0x48f162b2u, 0x0c20fdd9u, 0x62b6f02au, 0xc1398b69u, 0x6a42eccdu, 0xd81bdd53u, 0x7c08d552u,
    0x4d780a90u, 0xd7bb4450u, 0x4150ec67u, 0xd51957ecu, 0xe00d1f1fu, 0x0d688cddu, 0xcbc441a2u, 0x629068a0u,
    0x6e7324a1u, 0x025f8e95u, 0xc95aa452u, 0xa2b133e6u, 0x4454411bu, 0x650536dcu, 0x5547335fu, 0x0afcf257u,
    0x5ea8b1f4u, 0xd9b7f5c9u, 0xd30a6535u, 0x6c2f9f08u, 0x6ccf5dd0u, 0x2cb1f45fu, 0x7019b6b1u, 0xd80f5732u,
    0xf3c9eec0u, 0x84f4235cu, 0xabdef77cu, 0xb8f2a071u, 0x8aee4431u, 0x35ffda2cu, 0x6c75187fu, 0x889a9941u,
    0x96fbaa5du, 0x9ccc9c15u, 0x2c81a5f3u, 0xb64e469au, 0x4b41c2dbu, 0x35532d9eu, 0x367a84d1u, 0x0afbe39eu,
    0x64dfcbcfu, 0x521bf826u, 0xbc00104eu, 0x9cebe5a3u, 0xdc248449u, 0xb97f1318u, 0x295b8974u, 0xc541f8b6u,
    0x484e0b27u, 0x3d956bd0u, 0x5303d47bu, 0x2528a191u, 0xfdda73a3u, 0x04be52beu, 0x162871c2u, 0x98e4c9a3u,
    0xa2447701u, 0xcd792361u, 0x3e7d28b6u, 0x89db9321u, 0xf8b19dacu, 0x7476d16fu, 0x38821b29u, 0xb355a41eu,
    0x8320d022u, 0x77112953u, 0xa282adbdu, 0x652594aau, 0xc5133c16u, 0x0b312290u, 0x9d660bb0u, 0xe88b6e1bu,
    0xbc03698eu, 0x02a00354u, 0xb5dadc07u, 0x6aadc683u, 0xc0d563feu, 0xd76dd8aeu, 0x9dac715bu, 0xdb934732u,
    0xefd7faa7u, 0xb97c657au, 0x723ddc4au, 0x71e0b5deu, 0x2a9ea7bau, 0x89eedfa5u, 0xab2274d1u, 0x04d1a0e6u
};

int main(int argc, char **argv) { @autoreleasepool {
    const char *bug = "i91-intel-swap-loop-reload";
    id<MTLDevice> dev = reproDevice(argc, argv, "Intel");
    if (!dev) return SKIP(bug, "no such GPU");
    return reproFuzzKernel(bug, dev, src, want, "two threadgroup words swapped in a loop through pointers that may alias come out right");
}}
