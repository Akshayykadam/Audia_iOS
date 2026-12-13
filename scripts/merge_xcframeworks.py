"""Merge validated Catalyst slices without removing existing iOS slices."""
import pathlib
import plistlib
import shutil
import sys

from validate_mac_ffmpeg import LIBRARIES, validate

source, destination = map(pathlib.Path, sys.argv[1:])
validate(source)
destination.mkdir(parents=True, exist_ok=True)
for name in LIBRARIES:
    src = source / (name + ".xcframework")
    dst = destination / src.name
    if not dst.exists():
        shutil.copytree(src, dst, symlinks=True)
        continue
    manifest = plistlib.loads((dst / "Info.plist").read_bytes())
    incoming = plistlib.loads((src / "Info.plist").read_bytes())
    for item in incoming["AvailableLibraries"]:
        identifier = item["LibraryIdentifier"]
        target = dst / identifier
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(src / identifier, target, symlinks=True)
        manifest["AvailableLibraries"] = [old for old in manifest["AvailableLibraries"]
                                          if old["LibraryIdentifier"] != identifier]
        manifest["AvailableLibraries"].append(item)
    (dst / "Info.plist").write_bytes(plistlib.dumps(manifest))
validate(destination)
