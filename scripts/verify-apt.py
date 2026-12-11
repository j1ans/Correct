"""Check APT indexes and the three binary packages just uploaded."""
from hashlib import sha256
from pathlib import Path
import sys
import time
from urllib.request import urlopen

BASE = "https://repo.xpwn.cn/"
ARCHES = {"iphoneos-arm", "iphoneos-arm64", "iphoneos-arm64e"}


def verify(directory):
    index = urlopen(BASE + "Packages", timeout=20).read()
    release = urlopen(BASE + "Release", timeout=20).read().decode()
    if f"{sha256(index).hexdigest()} {len(index)} Packages" not in release:
        raise ValueError("The Release file has not caught up with Packages")
    seen = {}
    for stanza in index.decode().strip().split("\n\n"):
        fields = dict(line.split(": ", 1) for line in stanza.splitlines()
                      if ": " in line and not line.startswith(" "))
        package = fields["Package"]
        seen.setdefault(package, set()).add(fields["Architecture"])
        if package != "cn.xpwn.correct":
            continue
        filename = f"{package}_{fields['Version']}_{fields['Architecture']}.deb"
        if fields["Filename"] != "debs/" + filename:
            raise ValueError("Unexpected path")
        expected = (directory / filename).read_bytes()
        remote = urlopen(BASE + fields["Filename"], timeout=20).read()
        if remote != expected or sha256(remote).hexdigest() != fields["SHA256"]:
            raise ValueError("Unexpected package content")
        print("Verified", filename)
    for package in ("cn.xpwn.correct", "com.akeboshi.translyrics"):
        if seen.get(package) != ARCHES:
            raise ValueError(f"Incomplete package set for {package}")


if __name__ == "__main__":
    for attempt in range(4):
        try:
            verify(Path(sys.argv[1]))
            break
        except (OSError, ValueError):
            if attempt == 3:
                raise
            time.sleep(5)
