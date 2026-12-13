"""Fail if any required FFmpegKit library lacks an arm64 Catalyst binary."""
import pathlib
import plistlib
import sys

LIBRARIES = ["ffmpegkit"] + ["fk_" + name for name in (
    "libavcodec", "libavdevice", "libavfilter", "libavformat", "libavutil",
    "libswresample", "libswscale",
)]

def validate(root):
    for name in LIBRARIES:
        folder = root / (name + ".xcframework")
        manifest = plistlib.loads((folder / "Info.plist").read_bytes())
        matches = [item for item in manifest["AvailableLibraries"]
                   if item["SupportedPlatform"] == "ios"
                   and item.get("SupportedPlatformVariant") == "maccatalyst"
                   and "arm64" in item["SupportedArchitectures"]]
        if len(matches) != 1:
            raise ValueError(f"{name}: expected one arm64 Catalyst slice")
        item = matches[0]
        framework = folder / item["LibraryIdentifier"] / item["LibraryPath"]
        info_path = framework / "Resources/Info.plist" if (framework / "Versions").exists() else framework / "Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        if not (framework / info["CFBundleExecutable"]).is_file():
            raise ValueError(f"{name}: missing framework executable")

if __name__ == "__main__":
    validate(pathlib.Path(sys.argv[1]))
