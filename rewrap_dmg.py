import ctypes
import hashlib
import hmac
import os
from pathlib import Path
import shutil
import struct
import tempfile

AES = 0x80000001
TRIPLE_DES = 0x11
CIPHERS = {"3des": TRIPLE_DES, "aes192": AES}
PREFIX_SIZE = 0x4c
RECORD_PREFIX = 0x68


def crypt(data, key, iv, algorithm, decrypt=False):
    common_crypto = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    function = common_crypto.CCCrypt
    function.argtypes = [
        ctypes.c_uint, ctypes.c_uint, ctypes.c_uint,
        ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
        ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
        ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t),
    ]
    function.restype = ctypes.c_int
    block = 16 if algorithm == AES else 8
    output = ctypes.create_string_buffer(len(data) + block)
    written = ctypes.c_size_t()
    result = function(
        int(decrypt), 0 if algorithm == AES else 2, 1,  # PKCS#7 CBC
        key, len(key), iv.ljust(block, b"\0"), data, len(data),
        output, len(output), ctypes.byref(written),
    )
    if result:
        raise ValueError("Could not unwrap the key record"
                         if decrypt else f"CommonCrypto encryption failed ({result})")
    return output.raw[:written.value]


def read_exact(image, size):
    result = image.read(size)
    if len(result) != size:
        raise ValueError("Truncated encrypted image")
    return result


def read_header(image):
    size = os.fstat(image.fileno()).st_size
    prefix = read_exact(image, PREFIX_SIZE)
    if prefix[:8] != b"encrcdsa" or struct.unpack_from(">I", prefix, 8)[0] != 2:
        raise ValueError("Expected an encrcdsa v2 encrypted image")
    iv_size, mode, algorithm, key_bits, prng, prng_bits = struct.unpack_from(">6I", prefix, 0xc)
    block_size, data_size, data_offset, count = struct.unpack_from(">IQQI", prefix, 0x34)
    if (iv_size, mode, algorithm, prng, prng_bits) != (16, 5, AES, 91, 160) or key_bits not in (128, 256):
        raise ValueError("Unsupported payload encryption parameters")
    table_end = PREFIX_SIZE + count * 20
    if not count or not table_end <= data_offset <= size or not data_size or block_size < 16 or block_size % 16:
        raise ValueError("Invalid encrypted image bounds")
    stored_size = (data_size + block_size - 1) // block_size * block_size
    if stored_size > size - data_offset:
        raise ValueError("Truncated encrypted payload")
    entries = [struct.unpack(">IQQ", read_exact(image, 20)) for _ in range(count)]
    previous_end = table_end
    for _, offset, length in sorted(entries, key=lambda item: item[1]):
        if not length or offset < previous_end or offset + length > data_offset:
            raise ValueError("Overlapping or out-of-bounds key records")
        previous_end = offset + length
    return key_bits, data_offset, entries


def rewrite_record(record, password, target, key_bits):
    if len(record) < RECORD_PREFIX:
        raise ValueError("Truncated passphrase record")
    kdf, prng, iterations, salt_size = struct.unpack_from(">4I", record)
    iv_size = struct.unpack_from(">I", record, 0x30)[0]
    bits, algorithm, padding, mode, blob_size = struct.unpack_from(">5I", record, 0x54)
    if (kdf, prng, bits, padding, mode, iv_size) != (103, 0, 192, 7, 6, 8):
        raise ValueError("Unsupported passphrase record parameters")
    block = 16 if algorithm == AES else 8
    if algorithm not in (AES, TRIPLE_DES) or not iterations or not 0 < salt_size <= 32:
        raise ValueError("Unsupported wrapping cipher or key derivation parameters")
    if not blob_size or blob_size % block or blob_size > len(record) - RECORD_PREFIX:
        raise ValueError("Invalid wrapped key size")

    key = hashlib.pbkdf2_hmac("sha1", password, record[0x10:0x10 + salt_size], iterations, dklen=24)
    iv = bytes(record[0x34:0x34 + iv_size])
    plaintext = crypt(bytes(record[RECORD_PREFIX:RECORD_PREFIX + blob_size]), key, iv, algorithm, decrypt=True)
    if len(plaintext) != key_bits // 8 + 20 + 5 or not plaintext.endswith(b"CKIE\0"):
        raise ValueError("Incorrect password or damaged key record")
    if algorithm == target:
        return bytes(record), plaintext, False

    wrapped = crypt(plaintext, key, iv, target)
    if len(wrapped) > len(record) - RECORD_PREFIX:
        raise ValueError("Key record has insufficient space for the requested wrapping cipher")
    if not hmac.compare_digest(crypt(wrapped, key, iv, target, decrypt=True), plaintext):
        raise ValueError("Wrapped key verification failed")
    result = bytearray(record)
    struct.pack_into(">I", result, 0x58, target)
    struct.pack_into(">I", result, 0x64, len(wrapped))
    span = max(blob_size, len(wrapped))
    result[RECORD_PREFIX:RECORD_PREFIX + span] = wrapped.ljust(span, b"\0")
    return bytes(result), plaintext, True


def rewrap(source, destination, password, target):
    """Write a new image after verifying all passphrase records with one password."""
    if target not in (AES, TRIPLE_DES):
        raise ValueError("Unsupported target wrapping cipher")
    if destination.exists() or destination.is_symlink():
        raise ValueError("Output already exists")
    changes = []
    passphrase_count = 0
    first_keys = None
    with source.open("rb") as image:
        before = os.fstat(image.fileno())
        key_bits, _, entries = read_header(image)
        for kind, offset, length in entries:
            if kind != 1:
                continue
            passphrase_count += 1
            image.seek(offset)
            record = read_exact(image, length)
            replacement, keys, changed = rewrite_record(record, password, target, key_bits)
            if first_keys is not None and not hmac.compare_digest(first_keys, keys):
                raise ValueError("Passphrase records contain inconsistent payload keys")
            first_keys = keys
            if changed:
                changes.append((offset, replacement))
        if not passphrase_count:
            raise ValueError("Image has no passphrase key records")

        with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".dmg-rewrap-", delete=False) as output:
            temporary = Path(output.name)
            try:
                image.seek(0)
                shutil.copyfileobj(image, output, length=1024 * 1024)
                after = os.fstat(image.fileno())
                if (before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
                        after.st_size, after.st_mtime_ns, after.st_ctime_ns):
                    raise ValueError("Source image changed during conversion")
                for offset, record in changes:
                    output.seek(offset)
                    output.write(record)
                output.flush()
                os.fsync(output.fileno())
                os.link(temporary, destination)
            finally:
                temporary.unlink(missing_ok=True)
    return len(changes), passphrase_count