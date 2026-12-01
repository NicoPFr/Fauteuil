"""Encrypt authenticated local snapshots with macOS CommonCrypto."""

import ctypes
import functools
import hmac
import json
import secrets
import zlib

VERSION = b"FH1"
BLOCK_SIZE = 16
TAG_SIZE = 32


@functools.lru_cache(maxsize=1)
def _platform_cipher():
    function = ctypes.CDLL("/usr/lib/system/libcommonCrypto.dylib").CCCrypt
    function.argtypes = [
        ctypes.c_uint, ctypes.c_uint, ctypes.c_uint,
        ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
        ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    function.restype = ctypes.c_int
    return function


def _aes(operation, data, key, iv):
    # kCCAlgorithmAES = 0, kCCOptionPKCS7Padding = 1 (CBC by default).
    output = ctypes.create_string_buffer(len(data) + BLOCK_SIZE)
    used = ctypes.c_size_t()
    status = _platform_cipher()(operation, 0, 1, key, len(key), iv,
                                data, len(data), output, len(output), ctypes.byref(used))
    if status:
        raise ValueError("Échec du chiffrement de l’historique.")
    return output.raw[:used.value]


def seal_snapshot(snapshot, key):
    if len(key) != 64:
        raise ValueError("Clé d’historique invalide.")
    iv = secrets.token_bytes(BLOCK_SIZE)
    data = zlib.compress(json.dumps(snapshot, separators=(",", ":")).encode())
    encrypted = VERSION + iv + _aes(0, data, key[:32], iv)
    return encrypted + hmac.digest(key[32:], encrypted, "sha256")


def open_snapshot(blob, key):
    if len(key) != 64 or not blob.startswith(VERSION) or len(blob) < len(VERSION) + 2 * BLOCK_SIZE + TAG_SIZE:
        raise ValueError("Historique chiffré invalide.")
    encrypted, signature = blob[:-TAG_SIZE], blob[-TAG_SIZE:]
    if not hmac.compare_digest(signature, hmac.digest(key[32:], encrypted, "sha256")):
        raise ValueError("L’intégrité de l’historique chiffré ne peut pas être vérifiée.")
    boundary = len(VERSION) + BLOCK_SIZE
    data = _aes(1, encrypted[boundary:], key[:32], encrypted[len(VERSION):boundary])
    return json.loads(zlib.decompress(data))
