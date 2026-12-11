#!/usr/bin/env python3
"""Publish a single app without replacing other packages to the flat APT repository."""

from datetime import datetime, timezone
from email.utils import format_datetime
import bz2
import fcntl
import gzip
import hashlib
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


ALLOWED = {"com.akeboshi.translyrics", "cn.xpwn.correct"}
ARCHITECTURES = {"iphoneos-arm", "iphoneos-arm64", "iphoneos-arm64e"}
PACKAGE_NAME = re.compile(r"[a-z0-9.]+_[0-9][0-9A-Za-z.+:~-]*_iphoneos-arm(?:64e?)?\.deb")
MAX_PACKAGE_SIZE = 10 * 1024 * 1024


def read_packages(directory, expected):
    packages = {}
    version = None
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as archive:
        for member in archive:
            if (not member.isfile() or not PACKAGE_NAME.fullmatch(member.name)
                    or not 0 < member.size <= MAX_PACKAGE_SIZE or len(packages) >= len(ARCHITECTURES)):
                raise ValueError("The upload must contain only the three expected .deb files.")
            path = directory / member.name
            with archive.extractfile(member) as source, path.open("xb") as output:
                shutil.copyfileobj(source, output)
            fields = [subprocess.check_output(["dpkg-deb", "-f", path, field], text=True).strip()
                      for field in ("Package", "Version", "Architecture")]
            package, package_version, architecture = fields
            if (package != expected or architecture not in ARCHITECTURES or architecture in packages
                    or path.name != f"{expected}_{package_version}_{architecture}.deb"
                    or (version is not None and package_version != version)):
                raise ValueError("Package identity, architecture, or version did not match the upload.")
            version = package_version
            packages[architecture] = path
    if packages.keys() != ARCHITECTURES:
        raise ValueError("The rootful, rootless, and RootHide packages are required.")
    return version, packages


def write_indexes(snapshot, pool):
    content = subprocess.check_output(
        ["dpkg-scanpackages", "--multiversion", "debs", "/dev/null"],
        cwd=snapshot,
    )
    indexes = {
        "Packages": content,
        "Packages.gz": gzip.compress(content, mtime=0),
        "Packages.bz2": bz2.compress(content),
        "Packages.xz": lzma.compress(content),
    }
    release = [
        "Origin: rick's repo",
        "Label: rick's repo",
        "Suite: stable",
        "Codename: stable",
        "Components: main",
        "Architectures: " + " ".join(sorted(ARCHITECTURES)),
        "Description: Rick's packages for iOS",
        "Date: " + format_datetime(datetime.now(timezone.utc), usegmt=True),
        "Acquire-By-Hash: yes",
    ]
    for name, data in indexes.items():
        (snapshot / name).write_bytes(data)
    for field, algorithm in (("MD5Sum", "md5"), ("SHA1", "sha1"), ("SHA256", "sha256"), ("SHA512", "sha512")):
        release.append(field + ":")
        for name, data in indexes.items():
            digest = hashlib.new(algorithm, data).hexdigest()
            release.append(f" {digest} {len(data)} {name}")
            if field in {"SHA256", "SHA512"}:
                by_hash = pool / "by-hash" / field / digest
                by_hash.parent.mkdir(parents=True, exist_ok=True)
                if not by_hash.exists():
                    os.link(snapshot / name, by_hash)
    (snapshot / "Release").write_text("\n".join(release) + "\n", encoding="utf-8")


def latest_set(current):
    versions = {}
    if not current.is_symlink():
        return versions
    for paragraph in (current / "Packages").read_text(encoding="utf-8").strip().split("\n\n"):
        fields = dict(line.split(": ", 1) for line in paragraph.splitlines()
                      if ": " in line and not line.startswith(" "))
        package, version = fields["Package"], fields["Version"]
        filename = Path(fields["Filename"]).name
        if not PACKAGE_NAME.fullmatch(filename) or filename != f"{package}_{version}_{fields['Architecture']}.deb":
            raise ValueError("Unexpected package in previous index.")
        if versions.setdefault(package, version) != version:
            raise ValueError("Conflicting versions in index.")
    return versions


def publish(repository, expected, version, packages):
    current = repository / "current"
    versions = latest_set(current)
    latest = versions.get(expected)
    if latest and subprocess.run(["dpkg", "--compare-versions", version, "le", latest]).returncode == 0:
        print(f"Already serving {expected} {latest}. Skipping {version}.")
        return
    versions[expected] = version
    pool = repository / "pool"
    debs = pool / "debs"
    debs.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="stage-", dir=repository) as working:
        snapshot = Path(working) / "index"
        snapshot.mkdir()
        (snapshot / "debs").mkdir()
        for package in packages.values():
            destination = debs / package.name
            if destination.exists():
                if destination.read_bytes() != package.read_bytes():
                    raise ValueError(f"An immutable package already exists for {package.name}.")
            else:
                package.chmod(0o644)
                os.link(package, destination)
        # Build one flat index containing the newest complete set per project.
        # The shared lock encloses reading, linking and switching the snapshot.
        for name, current_version in versions.items():
            for arch in ARCHITECTURES:
                filename = f"{name}_{current_version}_{arch}.deb"
                os.link(debs / filename, snapshot / "debs" / filename)
        write_indexes(snapshot, pool)
        shutil.rmtree(snapshot / "debs")
        (snapshot / ".version").write_text(versions.get("com.akeboshi.translyrics", version) + "\n", encoding="utf-8")
        published = repository / f"index-{expected}-{version}-{Path(working).name.removeprefix('stage-')}"
        snapshot.rename(published)
        next_link = Path(working) / "current"
        next_link.symlink_to(published.name)
        next_link.replace(current)
    print(f"Published {version} for rootful, rootless, and RootHide.")


def main():
    repository = Path(sys.argv[1]).resolve(strict=True)
    # The account's forced command pins the project for each deployment key.
    expected = sys.argv[2] if len(sys.argv) > 2 else "com.akeboshi.translyrics"
    if expected not in ALLOWED:
        raise ValueError("Unrecognized package.")
    os.umask(0o022)
    with tempfile.TemporaryDirectory(prefix="upload-", dir=repository) as upload:
        version, packages = read_packages(Path(upload), expected)
        with (repository / "publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            publish(repository, expected, version, packages)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, tarfile.TarError) as error:
        sys.exit(f"Could not publish packages: {error}")
