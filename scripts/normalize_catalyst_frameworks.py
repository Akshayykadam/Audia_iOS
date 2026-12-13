"""Convert flat Catalyst binary frameworks to macOS versioned bundles.

Some pinned MPVKit XCFrameworks ship valid Catalyst Mach-O binaries in an iOS
bundle layout. Xcode's Mac app validation and codesign require versioned bundles.
Only Catalyst slices in the local SwiftPM cache are changed; other slices retain
their original contents. Re-running this operation is harmless.
"""
import pathlib
import plistlib
import sys

def normalize(root):
    for manifest in root.rglob("*.xcframework/Info.plist"):
        data = plistlib.loads(manifest.read_bytes())
        changed = False
        for item in data.get("AvailableLibraries", []):
            if item.get("SupportedPlatformVariant") != "maccatalyst":
                continue
            framework = manifest.parent / item["LibraryIdentifier"] / item["LibraryPath"]
            info = framework / "Info.plist"
            if not info.is_file() or (framework / "Versions").exists():
                continue
            metadata = plistlib.loads(info.read_bytes())
            executable = metadata["CFBundleExecutable"]
            version = framework / "Versions/A"
            resources = version / "Resources"
            resources.mkdir(parents=True)
            for child in list(framework.iterdir()):
                if child.name == "Versions":
                    continue
                if child.name in (executable, "Headers", "Modules"):
                    child.rename(version / child.name)
                    (framework / child.name).symlink_to("Versions/Current/" + child.name)
                elif child.name == "_CodeSignature":
                    # The original signature becomes invalid after relocation.
                    import shutil
                    shutil.rmtree(child)
                else:
                    child.rename(resources / child.name)
            (framework / "Versions/Current").symlink_to("A")
            (framework / "Resources").symlink_to("Versions/Current/Resources")
            item["BinaryPath"] = item["LibraryPath"] + "/Versions/A/" + executable
            changed = True
        if changed:
            manifest.write_bytes(plistlib.dumps(data))

if __name__ == "__main__":
    normalize(pathlib.Path(sys.argv[1]))
