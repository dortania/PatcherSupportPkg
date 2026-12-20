"""Adapt the 12.5-25 Skylake driver's embedded MPS shader sources for Tahoe.

The compiler rejects the old air.convert asm declarations even when unused.
Only the nine kernels observed in the Spotlight prewarm path are covered.
The per-source hashes cover callers as well as the conversion declarations.
"""
import hashlib


KERNELS = {
    "conv_naive": "cc544def75847c89ce62f065d06264aa48a43939bcc941ac7fb1df8ee624e331",
    "conv_fp32_opt": "a3e7163d003ff7901fd1dfce521f766e3839a70ed3aef399bda6a41b977065a0",
    "conv_fp32_b2_opt": "3e89aa131dde06bd2f69bd5fb7e7cdef2c47297ce91125d5b0898c578106219e",
    "conv_accumulator": "b230563a54d33173461642c46fad5f48c6f8e689e78af9b5bc622f2197980df1",
    "conv_fp16_opt": "85fa333884d846f285f0470bd32507945030adfa06a0cd16ac912a2172b4d4d1",
    "conv_optimized": "3feff21cee4ceaaf66cef773178a5185396a6704ffb1fb5c5a7b98b1637bb78e",
    "intel_fully_connected": "67f1e9a57682e86c78cf9f8e4b05e89a18bb40b92255555dc9735c2f06346141",
    "intel_naive_pooling_generic": "88f6659a00e56e8da8c3a09323ffa5e5959134132547997fbb7c63ca18d8566b",
    "intel_outblock_pooling_generic": "286ce78b37a7c1de792ca1ddd9262f4b606b372dff614690ae74d0abbe64c2a7",
}
CONVERSIONS = (
    ("uint4", "ushort4", "u.v4i32.u.v4i16"),
    ("ushort4", "uint4", "u.v4i16.u.v4i32"),
    ("float4", "half4", "f.v4f32.f.v4f16"),
    ("half4", "float4", "f.v4f16.f.v4f32"),
)


def fix_msl(source: bytes) -> bytes:
    """Leave unknown, already converted, or unrelated kernels untouched."""
    if b"air_convert__uint4" not in source:
        return source
    digest = hashlib.sha256(source).hexdigest()
    if digest not in KERNELS.values():
        return source
    result = source
    for dst, src, intrinsic in CONVERSIONS:
        name = f"air_convert__{dst}"
        old = f'{dst} {name}({src} val) __asm("air.convert.{intrinsic}");'.encode()
        # Keep the original overload, parameter conversion, and return type.
        new = f"inline {dst} {name}({src} x){{return {dst}(x);}}".encode()
        if result.count(old) != 1 or len(new) > len(old):
            raise ValueError("Unexpected Intel shader declaration")
        result = result.replace(old, new.ljust(len(old), b" "))
    if b"__asm" in result or len(result) != len(source):
        raise ValueError("Incomplete conversion")
    return result


def source_pairs(data: bytes):
    """Identify the complete set of known MSL sources in a driver image."""
    found = set()
    for source in data.split(b"\0"):
        converted = fix_msl(source)
        if source == converted:
            continue
        match = [n for n in KERNELS if b"kernel void " + n.encode() + b"(" in source]
        if len(match) != 1 or match[0] in found:
            raise ValueError("Missing or ambiguous MPS kernel")
        found.add(match[0])
        yield match[0], source, converted
    if found != set(KERNELS):
        raise ValueError("Unsupported driver. All known source strings are required.")


def transform_build_input(blob: bytes) -> bytes:
    """Build-time filter on the exact PatcherSupportPkg development input only.

    No installed/release driver is accepted. The project handles its own
    normal validation, packaging and signing outside this transformation.
    """
    if hashlib.sha256(blob).hexdigest() != "21ab3325dffed51be50d240af59f076cb284f02108c7fb23fd2790f9c9ccccb4":
        raise ValueError("Unexpected 12.5-25 Skylake build input")
    result = blob
    for _, old, new in source_pairs(blob):
        if result.count(old) != 1:
            raise ValueError("Ambiguous shader source")
        result = result.replace(old, new, 1)
    if len(result) != len(blob) or result.count(b"__asm(") != blob.count(b"__asm(") - 4*len(KERNELS):
        raise ValueError("Unexpected extent of shader edits")
    return result
