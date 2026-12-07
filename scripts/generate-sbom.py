#!/usr/bin/env python3
"""Inventory a trusted Fauteuil macOS app or distribution ZIP in CycloneDX format."""

import argparse
import datetime as dt
import hashlib
import json
import os
import plistlib
import re
import subprocess
import tempfile
import uuid
import zipfile
from contextlib import contextmanager
from email import policy
from email.parser import BytesParser
from pathlib import Path
from urllib.parse import quote


SCHEMA = "https://cyclonedx.org/schema/bom-1.6.schema.json"


def digest(path):
    with path.open("rb") as stream:
        return [{"alg": "SHA-256", "content": hashlib.file_digest(stream, "sha256").hexdigest()}]


def property_value(name, value):
    return {"name": f"fauteuil:{name}", "value": value}


def command(*args):
    return subprocess.check_output(args, text=True, timeout=30, env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"})


@contextmanager
def bundle(path):
    if path.is_dir() and path.suffix == ".app":
        yield path
        return
    if not path.is_file() or path.suffix != ".zip":
        raise ValueError("An existing Fauteuil .app or distribution ZIP is required.")
    with tempfile.TemporaryDirectory(prefix="fauteuil-sbom-") as temporary:
        command("/usr/bin/ditto", "-x", "-k", str(path), temporary)
        apps = list(Path(temporary).glob("*.app"))
        if len(apps) != 1:
            raise ValueError("The distribution ZIP must contain a single top-level app.")
        yield apps[0].resolve()


class Inventory:
    def __init__(self, app, artifact):
        self.app = app
        self.components = []
        self.dependencies = {}
        self.info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.version = self.info["CFBundleShortVersionString"]
        self.root = self.info["CFBundleIdentifier"]
        if self.root != "io.github.nicopfr.fauteuil":
            raise ValueError("The bundle identifier does not belong to Fauteuil.")
        self.executable = app / "Contents/MacOS" / self.info["CFBundleExecutable"]
        self.architectures = sorted(command("/usr/bin/lipo", "-archs", str(self.executable)).split())
        self.application = {
            "type": "application", "bom-ref": self.root, "name": "Fauteuil", "version": self.version,
            "licenses": [{"expression": "MIT"}],
            "externalReferences": [{"type": "vcs", "url": "https://github.com/NicoPFr/Fauteuil"}],
            "properties": [property_value("architectures", ",".join(self.architectures)),
                           property_value("build", self.info["CFBundleVersion"]),
                           property_value("artifact", artifact.name)],
        }
        if artifact.is_file():
            self.application["hashes"] = digest(artifact)

    def add(self, ref, name, kind, parent, *, version=None, license=None, path=None, source=None, purl=None):
        entry = {"type": kind, "bom-ref": ref, "name": name}
        if version:
            entry["version"] = version
        if license:
            entry["licenses"] = [{"expression": license}]
        if path:
            entry["hashes"] = digest(path)
            entry["evidence"] = {"occurrences": [{"location": path.relative_to(self.app).as_posix()}]}
        if source:
            entry["externalReferences"] = [{"type": "vcs", "url": source}]
        if purl:
            entry["purl"] = purl
        self.components.append(entry)
        self.dependencies.setdefault(parent, []).append(ref)
        return entry

    def python_packages(self, prefix, runtime, python_ref):
        for metadata_path in sorted(runtime.glob("python/lib/python*/site-packages/*.dist-info/METADATA")):
            metadata = BytesParser(policy=policy.default).parsebytes(metadata_path.read_bytes())
            name, version = metadata["Name"], metadata["Version"]
            package = re.sub(r"[-_.]+", "-", name.lower())
            ref = f"{prefix}:pypi:{package}"
            entry = self.add(ref, name, "library", python_ref, version=version,
                             license=metadata.get("License-Expression"), purl=f"pkg:pypi/{package}@{quote(version, safe='')}")
            entry["evidence"] = {"occurrences": [{"location": metadata_path.relative_to(self.app).as_posix()}]}
            if package != "pip":
                continue
            # pip's own vendoring manifest describes the copies in the installed distribution.
            vendor = metadata_path.parent.parent / "pip/_vendor/vendor.txt"
            for vendor_name, vendor_version in re.findall(r"^\s*([\w.-]+)==([\w.+!-]+)", vendor.read_text(), re.M):
                key = re.sub(r"[-_.]+", "-", vendor_name.lower())
                self.add(f"{ref}:{key}", vendor_name, "library", ref, version=vendor_version,
                         purl=f"pkg:pypi/{key}@{quote(vendor_version, safe='')}")

    def runtime(self, architecture, root):
        prefix = f"runtime:{architecture}"
        py = (root / "bin/python3").resolve(strict=True)
        if not py.is_relative_to(root):
            raise ValueError("Bundled Python resolves outside its runtime directory.")
        probe = """import json, ssl, sqlite3, sys, tkinter, zlib
print(json.dumps([sys.version.split()[0], ssl.OPENSSL_VERSION.split()[1], sqlite3.sqlite_version,
                  zlib.ZLIB_RUNTIME_VERSION, tkinter.Tcl().eval('info patchlevel')]))"""
        python, openssl, sqlite, zlib, tcl = json.loads(command("/usr/bin/arch", f"-{architecture}", str(py), "-I", "-B", "-c", probe))
        python_ref = f"{prefix}:python"
        self.add(python_ref, "CPython", "application", self.root, version=python,
                 license="PSF-2.0", source="https://github.com/astral-sh/python-build-standalone", path=py)
        shared = root / "python/lib" / f"libpython{'.'.join(python.split('.')[:2])}.dylib"
        self.add(f"{prefix}:libpython", "libpython", "library", python_ref, version=python,
                 license="PSF-2.0", path=shared)
        links = command("/usr/bin/otool", "-L", str(shared))
        for key, name, version, license in [
            ("openssl", "OpenSSL", openssl, "Apache-2.0" if openssl.startswith("3.") else None),
            ("sqlite", "SQLite", sqlite, "blessing"),
            ("zlib", "zlib", zlib, "Zlib"),
            ("tcl", "Tcl", tcl, None),
        ]:
            if key == "zlib" and "/usr/lib/libz." in links:
                entry = self.add(f"{prefix}:{key}", name, "library", python_ref, license=license)
                entry["properties"] = [property_value("distribution", "external"),
                                       property_value("observed-host-version", version)]
            else:
                self.add(f"{prefix}:{key}", name, "library", python_ref, version=version,
                         license=license, purl=f"pkg:generic/{key}@{quote(version, safe='')}")
        tk = next(iter(sorted(root.glob("python/lib/libtcl*tk*.dylib"))), None)
        if tk:
            current_version = re.search(r"current version (\d+(?:\.\d+)+)", command("/usr/bin/otool", "-L", str(tk)))
            self.add(f"{prefix}:tk", "Tk", "library", python_ref, path=tk,
                     version=current_version.group(1) if current_version else None)
        self.python_packages(prefix, root, python_ref)

        deno = root / "bin/deno"
        versions = dict(re.findall(r"^(deno|v8|typescript)\s+(\S+)", command(str(deno), "--version"), re.M))
        deno_ref = f"{prefix}:deno"
        self.add(deno_ref, "Deno", "application", self.root, version=versions["deno"], license="MIT",
                 path=deno, source="https://github.com/denoland/deno")
        self.add(f"{prefix}:v8", "V8", "library", deno_ref, version=versions["v8"], source="https://chromium.googlesource.com/v8/v8")
        self.add(f"{prefix}:typescript", "TypeScript", "library", deno_ref, version=versions["typescript"],
                 license="Apache-2.0", purl=f"pkg:npm/typescript@{quote(versions['typescript'], safe='')}")

        ytdlp = root / "bin/yt-dlp"
        versions = {}
        with zipfile.ZipFile(ytdlp) as archive:
            for name, module in [("yt-dlp", "yt_dlp/version.py"), ("yt-dlp-ejs", "yt_dlp_ejs/_version.py")]:
                match = re.search(r"^__version__\s*=\s*(?:version\s*=\s*)?['\"]([^'\"]+)",
                                  archive.read(module).decode(), re.M)
                if match is None:
                    raise ValueError(f"Unable to read the embedded {name} version.")
                versions[name] = match.group(1)
        yt_ref = f"{prefix}:yt-dlp"
        self.add(yt_ref, "yt-dlp", "application", self.root, version=versions["yt-dlp"],
                 path=ytdlp, source="https://github.com/yt-dlp/yt-dlp", purl=f"pkg:pypi/yt-dlp@{versions['yt-dlp']}")
        self.add(f"{prefix}:yt-dlp-ejs", "yt-dlp-ejs", "library", yt_ref, version=versions["yt-dlp-ejs"],
                 source="https://github.com/yt-dlp/ejs", purl=f"pkg:pypi/yt-dlp-ejs@{versions['yt-dlp-ejs']}")
        self.dependencies[yt_ref].extend((python_ref, deno_ref))
        for name in ("ffmpeg", "ffprobe"):
            executable = root / "bin" / name
            version = command(str(executable), "-version").splitlines()[0].split()[2]
            license_text = command(str(executable), "-hide_banner", "-L")
            license = "LGPL-2.1-or-later" if "version 2.1 of the License" in license_text else None
            self.add(f"{prefix}:{name}", name, "application", self.root, version=version,
                     license=license, path=executable, source="https://git.ffmpeg.org/ffmpeg.git",
                     purl=f"pkg:generic/ffmpeg@{quote(version, safe='')}")

    def document(self):
        self.add("fauteuil:cinema", "Cinema", "file", self.root, path=self.executable)
        self.add("fauteuil:media-scan", "FauteuilMediaScan", "library", self.root, version=self.version,
                 license="MIT", path=self.app / "Contents/Frameworks/FauteuilMediaScan.dylib")
        macos = self.add("external:macos", "macOS", "operating-system", self.root)
        macos["properties"] = [property_value("distribution", "external"),
                               property_value("minimum-version", self.info["LSMinimumSystemVersion"])]
        runtimes = self.app / "Contents/Resources/runtime"
        packaged = {child.name for child in runtimes.iterdir() if child.is_dir()} if runtimes.is_dir() else set()
        if self.info.get("FauteuilBundledRuntime") and packaged != set(self.architectures):
            raise ValueError("Bundled runtime architectures do not match the application executable.")
        for architecture in sorted(packaged):
            self.runtime(architecture, runtimes / architecture)
        self.application["properties"].append(property_value(
            "runtime", "bundled" if packaged else "external-provided-at-runtime"))
        return {
            "$schema": SCHEMA, "bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1,
            "serialNumber": uuid.uuid4().urn,
            "metadata": {"timestamp": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                         "lifecycles": [{"phase": "post-build"}], "component": self.application},
            "components": self.components,
            "dependencies": [{"ref": ref, "dependsOn": sorted(deps)} for ref, deps in sorted(self.dependencies.items())],
            "compositions": [{"aggregate": "incomplete_third_party_only", "assemblies": [self.root]}],
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    artifact = args.artifact.resolve()
    if artifact == args.output.resolve():
        parser.error("The SBOM output must be separate from the input artifact.")
    with bundle(artifact) as app:
        payload = json.dumps(Inventory(app, artifact).document(), indent=2, ensure_ascii=False) + "\n"
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=args.output.parent, delete=False) as out:
        temporary = Path(out.name)
        try:
            out.write(payload)
            out.close()
            os.replace(temporary, args.output)
        finally:
            temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
