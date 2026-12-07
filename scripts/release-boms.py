#!/usr/bin/env python3
"""Verify release packages and synchronize their CycloneDX SBOMs."""

import argparse
import base64
import hashlib
import json
import os
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from urllib.error import URLError
from urllib.parse import quote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import UUID


ARCHITECTURES = {"Apple-Silicon": "arm64", "Intel": "x86_64"}


def release_tag():
    tag = os.environ.get("RELEASE_TAG", "")
    if not re.fullmatch(r"v\d+\.\d+\.\d+(?:-[A-Za-z0-9.-]+)?", tag):
        raise ValueError("RELEASE_TAG must be a Fauteuil version tag such as v1.5.22.")
    return tag


@dataclass(frozen=True)
class Package:
    variant: str
    bom: Path
    sha256: str
    build: str
    executable_sha256: str

    @property
    def version_key(self):
        return f"{release_tag()}-{self.variant}-{self.sha256}"

    @classmethod
    def read(cls, bom):
        document = json.loads(bom.read_text(encoding="utf-8"))
        component = document["metadata"]["component"]
        properties = {item["name"]: item["value"] for item in component["properties"]}
        artifact = f"{bom.stem.removesuffix('.cdx')}.zip"
        variant = artifact.removeprefix("Fauteuil-macOS-").removesuffix(".zip")
        digest, = [item["content"] for item in component["hashes"] if item["alg"] == "SHA-256"]
        executable, = [item for item in document["components"] if item.get("bom-ref") == "fauteuil:cinema"]
        executable_digest, = [item["content"] for item in executable["hashes"] if item["alg"] == "SHA-256"]
        UUID(document["serialNumber"].removeprefix("urn:uuid:"))
        if (
            variant not in ARCHITECTURES
            or bom.name != f"Fauteuil-macOS-{variant}.cdx.json"
            or document.get("bomFormat") != "CycloneDX"
            or component.get("bom-ref") != "io.github.nicopfr.fauteuil"
            or not any(item.get("phase") == "post-build" for item in document["metadata"]["lifecycles"])
            or component.get("version") != release_tag()[1:].split("-", 1)[0]
            or properties.get("fauteuil:artifact") != artifact
            or properties.get("fauteuil:architectures") != ARCHITECTURES[variant]
            or properties.get("fauteuil:runtime") != "bundled"
            or not re.fullmatch(r"[a-f0-9]{64}", digest)
            or not re.fullmatch(r"[a-f0-9]{64}", executable_digest)
        ):
            raise ValueError(f"{bom.name} does not describe the expected distribution package.")
        return cls(variant, bom, digest, properties["fauteuil:build"], executable_digest)


def verify(archive, bom):
    manifest = archive.with_name("SHA256SUMS.txt").read_text(encoding="utf-8")
    hashes = [
        match[1].lower() for line in manifest.splitlines()
        if (match := re.fullmatch(r"([a-fA-F0-9]{64})[ \t]+\*?(.+)", line))
        and match[2] == archive.name
    ]
    with archive.open("rb") as stream:
        actual = hashlib.file_digest(stream, "sha256").hexdigest()
    if hashes != [actual]:
        raise ValueError(f"{archive.name} has a missing, duplicate, or mismatched release checksum.")
    if bom is not None and Package.read(bom).sha256 != actual:
        raise ValueError(f"{bom.name} refers to a different archive.")
    print(f"Verified {archive.name} ({actual})")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Api:
    def __init__(self, base_url, headers):
        url = urlsplit(base_url)
        if (
            url.scheme != "https" or not url.hostname or url.username is not None
            or url.query or url.fragment
        ):
            raise ValueError("The destination must be an HTTPS URL without embedded credentials.")
        self.base_url = base_url.rstrip("/")
        self.headers = {"Accept": "application/json", "Content-Type": "application/json", **headers}
        self.opener = build_opener(NoRedirect())

    def request(self, method, path, body=None, headers=None, *, include_headers=False):
        data = json.dumps(body).encode() if body is not None else None
        req = Request(self.base_url + "/" + path, data=data, method=method,
                      headers={**self.headers, **(headers or {})})
        with self.opener.open(req, timeout=30) as response:
            payload = response.read()
            result = json.loads(payload) if payload else None
            return (result, response.headers) if include_headers else result

    def children(self, path, headers):
        separator = "&" if "?" in path else "?"
        start = 0
        while True:
            page = f"{path}{separator}range={start}-{start + 99}"
            batch, response_headers = self.request("GET", page, headers=headers, include_headers=True)
            yield from batch
            start += len(batch)
            total = response_headers.get("Content-Range", "").rpartition("/")[2]
            if not batch or (start >= int(total) if total.isdecimal() else len(batch) < 100):
                return


def packages(directory):
    return [Package.read(directory / f"Fauteuil-macOS-{variant}.cdx.json") for variant in ARCHITECTURES]


def dependency_track(api, package):
    upload = api.request("PUT", "api/v1/bom", {
        "autoCreate": True,
        "projectName": os.environ["GITHUB_REPOSITORY"],
        "projectVersion": package.version_key,
        "bom": base64.b64encode(package.bom.read_bytes()).decode("ascii"),
    })
    UUID(upload["token"])
    print(f"Dependency-Track accepted {package.bom.name} for processing.")


def glpi_sync(api, package_list):
    software = int(required_setting("GLPI_SOFTWARE_ID"))
    project = int(required_setting("GLPI_PROJECT_ID"))
    if min(software, project) < 1:
        raise ValueError("GLPI requires positive software and project IDs.")

    session = api.request("GET", "initSession")
    headers = {"Session-Token": session["session_token"]}
    # GLPI requires the user token for opening the session only.
    api.headers.pop("Authorization")
    try:
        version_path = f"Software/{software}/SoftwareVersion"
        versions = {item["name"] for item in api.children(version_path, headers)}
        api.request("GET", f"Project/{project}", headers=headers)
        project_link = {"projects_id": project, "itemtype": "Software", "items_id": software}

        def is_linked():
            query = urlencode({f"searchText[{field}]": value for field, value in project_link.items()})
            items = api.children(f"Item_Project?{query}", headers)
            return any(all(str(item.get(key)) == str(value) for key, value in project_link.items())
                       for item in items)

        if not is_linked():
            try:
                api.request("POST", "Item_Project", {"input": project_link}, headers)
            except URLError:
                # A run for another tag may have added the same project link.
                if not is_linked():
                    raise

        repo = os.environ["GITHUB_REPOSITORY"]
        tag = quote(release_tag(), safe="")
        release_url = f"{os.environ['GITHUB_SERVER_URL']}/{repo}/releases"
        for package in package_list:
            if package.version_key not in versions:
                comment = "\n".join((
                    f"GitHub: {release_url}/tag/{tag}",
                    f"SBOM: {release_url}/download/{tag}/{package.bom.name}",
                    f"Build: {package.build}",
                    f"SHA-256 (ZIP): {package.sha256}",
                    f"SHA-256 (Cinema): {package.executable_sha256}",
                ))
                api.request("POST", "SoftwareVersion", {"input": {
                    "softwares_id": software, "name": package.version_key, "comment": comment,
                }}, headers)
            print(f"GLPI records {package.bom.name} under software {software}, project {project}.")
    finally:
        api.request("GET", "killSession", headers=headers)


def required_setting(name):
    if not (value := os.environ.get(name)):
        raise ValueError(f"{name} must be configured for this destination.")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    check = commands.add_parser("verify")
    check.add_argument("archive", type=Path)
    check.add_argument("bom", type=Path, nargs="?")
    for name in ("dependency-track", "glpi"):
        commands.add_parser(name).add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "verify":
            verify(args.archive, args.bom)
        elif args.command == "dependency-track":
            if os.environ.get("DTRACK_URL"):
                api = Api(os.environ["DTRACK_URL"], {"X-Api-Key": required_setting("DTRACK_API_KEY")})
                for package in packages(args.directory):
                    dependency_track(api, package)
            else:
                print("Dependency-Track skipped: DTRACK_URL is unset.")
        elif os.environ.get("GLPI_API_URL"):
            headers = {"Authorization": f"user_token {required_setting('GLPI_USER_TOKEN')}"}
            if os.environ.get("GLPI_APP_TOKEN"):
                headers["App-Token"] = os.environ["GLPI_APP_TOKEN"]
            glpi_sync(Api(os.environ["GLPI_API_URL"], headers), packages(args.directory))
        else:
            print("GLPI skipped: GLPI_API_URL is unset.")
    except (OSError, ValueError, KeyError) as error:
        print(f"Release BOM synchronization failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
