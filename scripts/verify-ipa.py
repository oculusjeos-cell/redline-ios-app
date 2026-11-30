import argparse
import hashlib
import plistlib
import struct
from pathlib import Path
from zipfile import ZipFile


def require(condition, error):
    if not condition:
        raise SystemExit(error)


FREE_ACCOUNT_ENTITLEMENTS = {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
                             "keychain-access-groups"}


def embedded_entitlements(binary):
    """The entitlements plist in the code signature, if the executable carries one."""
    _, _, _, _, commands, _, _, _ = struct.unpack_from("<8I", binary)
    offset = 32
    for _ in range(commands):
        command, length = struct.unpack_from("<2I", binary, offset)
        if command == 0x1D:
            start, size = struct.unpack_from("<2I", binary, offset + 8)
            blob = binary[start:start + size]
            if len(blob) < 12 or struct.unpack_from(">I", blob)[0] != 0xFADE0CC0:
                return {}
            for index in range(struct.unpack_from(">I", blob, 8)[0]):
                _, item = struct.unpack_from(">2I", blob, 12 + index * 8)
                magic, item_length = struct.unpack_from(">2I", blob, item)
                if magic == 0xFADE7171:
                    return plistlib.loads(blob[item + 8:item + item_length])
            return {}
        offset += length
    return {}


def verify_binary(binary):
    magic, cpu, _, binary_type, commands, size, _, _ = struct.unpack_from("<8I", binary)
    require(magic == 0xFEEDFACF and cpu == 0x0100000C and binary_type == 2, "Expected a thin ARM64 Mach-O executable")
    require(32 + size <= len(binary), "Invalid Mach-O command region")
    offset = 32
    ios = False
    for _ in range(commands):
        command, length = struct.unpack_from("<2I", binary, offset)
        require(length >= 8 and offset + length <= 32 + size, "Invalid Mach-O load command")
        if command == 0x32:
            platform, minimum = struct.unpack_from("<2I", binary, offset + 8)
            ios = platform == 2 and minimum == 0x120000
        elif command == 0x2C:
            require(struct.unpack_from("<I", binary, offset + 16)[0] == 0, "The executable is encrypted")
        offset += length
    require(ios and offset == 32 + size, "Expected an iOS device executable with iOS 18.0 minimum")
    extra = set(embedded_entitlements(binary)) - FREE_ACCOUNT_ENTITLEMENTS
    require(not extra, f"Entitlements a free Apple Account cannot sign: {sorted(extra)}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--sha256-file", type=Path)
    parser.add_argument("--without-extension", action="store_true",
                        help="Verify the fallback IPA that has the Live Activity extension removed")
    args = parser.parse_args()
    digest = hashlib.sha256(args.ipa.read_bytes()).hexdigest()
    if args.sha256_file:
        require(digest == args.sha256_file.read_text(encoding="ascii").split()[0].lower(), "SHA-256 mismatch")

    root = "Payload/Redline.app/"
    with ZipFile(args.ipa) as archive:
        require(archive.testzip() is None, "IPA ZIP integrity check failed")
        names = archive.namelist()
        require(len(names) == len(set(names)), "Duplicate paths in IPA")
        require(all(name == "Payload/" or name.startswith(root) for name in names), "Unexpected path in IPA")
        require(not any(".." in name.split("/") or "\\" in name for name in names), "Unsafe path in IPA")
        info = plistlib.loads(archive.read(root + "Info.plist"))
        verify_binary(archive.read(root + info["CFBundleExecutable"]))
        require(info["CFBundleIdentifier"] == "com.redline.telemetry.personal", "Unexpected app identity")
        require(info["UIBackgroundModes"] == ["location", "audio"], "Background location or spoken guidance mode missing")
        for key in ("NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSMotionUsageDescription"):
            require(bool(info.get(key)), f"Required usage string missing: {key}")
        require(any(item["UTTypeIdentifier"] == "com.redline.telemetry.backup" for item in info["UTExportedTypeDeclarations"]),
                "Redline backup file type is missing")
        require(root + "embedded.mobileprovision" not in names, "Unexpected provisioning profile in unsigned IPA")
        require(root + "Assets.car" in names and root + "PrivacyInfo.xcprivacy" in names, "App assets or privacy manifest missing")
        if args.without_extension:
            require(not any(name.startswith(root + "PlugIns/") for name in names), "The fallback IPA still has an extension")
            print("Verified ARM64 iOS 18+ IPA without the Live Activity extension, background location and audio, privacy keys, "
                  "backup type, free-account entitlements, and no embedded profile.")
            print(f"SHA-256 {digest}")
            return
        require(info.get("NSSupportsLiveActivities") is True, "Live Activities are not enabled")
        activity = root + "PlugIns/RedlineNavigationActivity.appex/"
        require(activity + "Info.plist" in names, "Live Activity extension missing")
        require(sorted({name[len(root + "PlugIns/"):].split("/")[0] for name in names if name.startswith(root + "PlugIns/")} - {""})
                == ["RedlineNavigationActivity.appex"], "Unexpected extension in IPA")
        extension = plistlib.loads(archive.read(activity + "Info.plist"))
        verify_binary(archive.read(activity + extension["CFBundleExecutable"]))
        require(extension["CFBundleIdentifier"] == "com.redline.telemetry.personal.navigation", "Unexpected Live Activity extension identity")
        require(extension["CFBundleIdentifier"].startswith(info["CFBundleIdentifier"] + "."), "Extension bundle id does not nest under the app")
        require(extension["CFBundlePackageType"] == "XPC!", "Live Activity extension is not packaged as an app extension")
        require(not extension.get("NSExtension", {}).get("NSExtensionPrincipalClass"), "Unexpected principal class for a WidgetKit extension")
        require(extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension", "Live Activity extension point missing")
        require(all(extension[key] == info[key] for key in ("CFBundleShortVersionString", "CFBundleVersion")),
                "Live Activity extension version differs from the app")
        require(activity + "embedded.mobileprovision" not in names, "Unexpected provisioning profile in the Live Activity extension")

    print("Verified ARM64 iOS 18+ IPA and Live Activity extension, background location and audio, privacy keys, backup type, "
          "free-account entitlements, and no embedded profile.")
    print(f"SHA-256 {digest}")


if __name__ == "__main__":
    main()
