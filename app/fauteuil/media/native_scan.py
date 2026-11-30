"""Enumerate local media candidates without walking Python objects per directory entry."""

import ctypes
import os
from pathlib import Path

from fauteuil import config


def _load():
    path = config.APP_ROOT.parent / "Frameworks" / "FauteuilMediaScan.dylib"
    try:
        library = ctypes.CDLL(os.fspath(path))
        scan = library.fauteuil_scan_media
        release = library.fauteuil_free_media
    except (OSError, AttributeError):
        return None
    scan.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_size_t)]
    scan.restype = ctypes.c_int
    release.argtypes = [ctypes.c_void_p]
    release.restype = None
    return scan, release


_scanner = _load()


def media_files(root, suffixes):
    if _scanner is not None:
        scan, release = _scanner
        output, size = ctypes.c_void_p(), ctypes.c_size_t()
        if scan(os.fsencode(root), ctypes.byref(output), ctypes.byref(size)) == 0:
            try:
                entries = ctypes.string_at(output, size.value)[:-1].split(b"\0") if size.value else ()
            finally:
                release(output)
            # Filter user-level path suffixes in Python as well to preserve its rules.
            for entry in entries:
                path = Path(os.fsdecode(entry))
                if path.suffix.lower() in suffixes:
                    yield path
            return
    for directory, _, names in os.walk(root, followlinks=False):
        for name in names:
            path = Path(directory, name)
            if path.suffix.lower() in suffixes and path.is_file() and not path.is_symlink():
                yield path
