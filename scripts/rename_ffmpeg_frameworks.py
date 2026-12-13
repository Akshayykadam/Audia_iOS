"""Disambiguate FFmpegKit from MPVKit on case-insensitive volumes.

Supports flat iOS frameworks and versioned Catalyst frameworks, including their
symlinks, manifests, real executable names, and transitive install names.
"""
import pathlib
import plistlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
names = {name: "fk_" + name for name in (
    "libavcodec", "libavdevice", "libavfilter", "libavformat", "libavutil",
    "libswresample", "libswscale",
)}
for old, new in names.items():
    folder = root / (old + ".xcframework")
    if not folder.exists():
        continue
    renamed = root / (new + ".xcframework")
    folder.rename(renamed)
    for framework in list(renamed.rglob(old + ".framework")):
        target = framework.with_name(new + ".framework")
        framework.rename(target)
        # Rename the physical binaries first, then repair the public symlink.
        for binary in list(target.rglob(old)):
            if binary.is_symlink():
                link = str(binary.readlink())
                binary.unlink()
                binary.with_name(new).symlink_to(link.rsplit("/", 1)[0] + "/" + new)
            elif binary.is_file():
                binary.rename(binary.with_name(new))
        for info in target.rglob("Info.plist"):
            data = plistlib.loads(info.read_bytes())
            data["CFBundleExecutable"] = new
            info.write_bytes(plistlib.dumps(data))
    manifest = renamed / "Info.plist"
    data = plistlib.loads(manifest.read_bytes())
    for item in data["AvailableLibraries"]:
        for key in ("LibraryPath", "BinaryPath"):
            if key in item:
                item[key] = item[key].replace(old + ".framework", new + ".framework")
                if key == "BinaryPath" and item[key].endswith("/" + old):
                    item[key] = item[key][:-len(old)] + new
    manifest.write_bytes(plistlib.dumps(data))

for binary in root.rglob("*"):
    if not binary.is_file() or binary.is_symlink() or binary.name not in {*names.values(), "ffmpegkit"}:
        continue
    result = subprocess.run(["otool", "-L", str(binary)], capture_output=True, text=True, check=True)
    binary.chmod(binary.stat().st_mode | 0o200)
    for line in result.stdout.splitlines()[1:]:
        dependency = line.strip().split(" (", 1)[0]
        replacement = dependency
        for old, new in names.items():
            replacement = replacement.replace(old + ".framework/", new + ".framework/")
            if replacement.endswith("/" + old):
                replacement = replacement[:-len(old)] + new
        if replacement != dependency:
            subprocess.run(["install_name_tool", "-change", dependency, replacement, str(binary)], check=True)
    framework = next(parent for parent in binary.parents if parent.suffix == ".framework")
    install_name = "@rpath/" + framework.name + "/" + str(binary.relative_to(framework))
    subprocess.run(["install_name_tool", "-id", install_name, str(binary)], check=True)
