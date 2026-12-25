"""
Postprocess binaries on CI
"""

# TODO: We need a proper way to identify and sign bundles. Unfortunately Apple does not make this easy.

import plistlib
import subprocess
import sys
from pathlib import Path

from skl_mps import transform_build_input

# Configurable options

IDENTITY = "OpenCore Legacy Patcher Software Signing"
TARGET_DIR = Path("Universal-Binaries")
UNUSED = [
    # Mojave and Catalina non-Metal Patches
    # No longer used by us, but nice for reference
    "10.13.6-18",
    "10.13.6-19",
    "10.14.4-18",
    "10.14.4-19",
    "10.14.6-19",

    # These binaries are no longer used by the patcher
    "11.0 Beta 3",
    "11.0 Beta 3-22",
    "11.7.10-22",
    "12.5 Beta 2",
    "12.5-3802",
    "12.5-3802-22",
    "12.5-3802-23",
    "13.2.1",
    "13.2.1-22",
    "13.2.1-23",
    "13.2.1-24",
    "13.2.1-25",
    "13.2.1-3802",
    "13.6-24",
    "13.6-25",
    "13.6.5",
    "13.6.5-23",
    "13.6.5-24",
    "13.7.2-22",
    "14.0 Beta 3",
    "14.0 Beta 3-24",
    "14.0-3802",
    "14.2 Beta 1",
    "15.0 Beta 7",
    "15.0 Beta 8",
    "15.1 Beta 4",

    # Nvidia Web Driver Patches
    # Remove .pkg, unused by patcher
    "WebDriver-387.10.10.10.40.140/WebDriver-387.10.10.10.40.140.pkg",
    "WebDriver-387.10.10.10.40.140/WebDriver-387.10.10.15.15.108.pkg",
]
BUNDLED_3802_SERVICES = {"13.7.8-3802", "14.8.9-3802", "15.8.2-3802", "26.7.2-3802"}
BUNDLED_DRIVERS = {
    "12.7.6-GCN":             {"AMDRadeonVADriver.bundle", "AMDRadeonVADriver2.bundle"},
    "12.7.6": {
        "AMDRadeonX4000GLDriver.bundle", "AMDRadeonVADriver.bundle", "AMDRadeonVADriver2.bundle",
        "AppleIntelBDWGraphicsGLDriver.bundle", "AppleIntelBDWGraphicsVADriver.bundle", "AppleIntelBDWGraphicsVAME.bundle",
    },
    "12.7.6-31001":           {"AppleIntelBDWGraphicsMTLDriver.bundle"},
    "12.7.6-31001-24":        {"AppleIntelBDWGraphicsMTLDriver.bundle"},
    "12.7.6-31001-25":        {"AppleIntelBDWGraphicsMTLDriver.bundle"},
    "12.7.6-GCN-Extended-22": {"AMDMTLBronzeDriver.bundle", "AMDShared.bundle"},
    "12.7.6-GCN-Extended-23": {"AMDMTLBronzeDriver.bundle", "AMDShared.bundle"},
    "12.7.6-GCN-Extended-24": {"AMDMTLBronzeDriver.bundle"},
    "12.7.6-GCN-Extended-25": {"AMDMTLBronzeDriver.bundle"},
    "11.7.10-3802":       {"AppleIntelHD4000GraphicsMTLDriver.bundle"},
    "11.7.10-3802-21":    {"AppleIntelHD4000GraphicsMTLDriver.bundle"},
    "11.7.10-3802-24":    {"AppleIntelHD4000GraphicsMTLDriver.bundle"},
    "12.7.6-3802":        {"AppleIntelHD5000GraphicsMTLDriver.bundle"},
    "12.7.6-3802-24":     {"AppleIntelHD5000GraphicsMTLDriver.bundle"},
    "12.0 Beta 6":        {"GeForceAIRPlugin.bundle", "GeForceGLDriver.bundle", "GeForceMTLDriver.bundle"},
    "12.0 Beta 6-21":     {"GeForceMTLDriver.bundle"},
    "12.0 Beta 6-3802":   {"GeForceAIRPlugin.bundle", "GeForceMTLDriver.bundle"},
    "12.0 Beta 6-3802-24": {"GeForceAIRPlugin.bundle", "GeForceMTLDriver.bundle"},
    "12.0 Beta 6-3802-25": {"GeForceMTLDriver.bundle"},
}

# Constants

MACHO_MAGIC = {
    "MH_MAGIC": b"\xfe\xed\xfa\xce",
    "MH_CIGAM": b"\xce\xfa\xed\xfe",
    "MH_MAGIC_64": b"\xfe\xed\xfa\xcf",
    "MH_CIGAM_64": b"\xcf\xfa\xed\xfe",
    "FAT_MAGIC": b"\xbe\xba\xfe\xca",
    "FAT_CIGAM": b"\xca\xfe\xba\xbe",
}


def clean_unused():
    """
    Remove unused files and folders
    """

    for path in UNUSED:
        path = TARGET_DIR / path
        if path.exists():
            print(f"Removing: {path}")
            subprocess.check_output(["rm", "-rf", path])

    for path in TARGET_DIR.rglob(".DS_Store"):
        print(f"Removing: {path}")
        path.unlink()


def get_machos(directory=TARGET_DIR):
    """
    Get all machos in a directory
    """

    machos: dict[Path, bytes] = {}
    for file in directory.rglob("*"):
        if not file.is_file() or file.is_symlink():
            continue
        with file.open("rb") as f:
            magic = f.read(4)
            if magic in MACHO_MAGIC.values():
                machos[file] = magic
    return dict(sorted(machos.items(), key=lambda item: item[0]))


def bundle_for_macho(file: Path) -> Path | None:
    payload = file.relative_to(TARGET_DIR).parts[0]
    bundle_names = BUNDLED_DRIVERS.get(payload, set())
    if payload in BUNDLED_3802_SERVICES:
        bundle_names = {"MTLCompilerService.xpc"}
    return next((parent for parent in file.parents if parent.name in bundle_names), None)


def bundle_executable(bundle: Path) -> Path:
    contents = bundle / "Contents"
    with (contents / "Info.plist").open("rb") as plist:
        return contents / "MacOS" / plistlib.load(plist)["CFBundleExecutable"]


def thin_macho(file: Path, magic: bytes):
    """
    Run lipo to thin a fat macho
    """

    if magic in (MACHO_MAGIC["FAT_MAGIC"], MACHO_MAGIC["FAT_CIGAM"]):
        subprocess.check_output(["lipo", "-thin", "x86_64", "-output", file, file])


def signing_sanity_checks(file: Path) -> tuple[bool, bool]:  # (valid, needs_signing)
    """
    Run codesign -dvvv and codesign --verify to check if a binary is signed correctly
    """

    with file.open("rb") as f:
        magic = f.read(4)
        if magic not in (MACHO_MAGIC["MH_CIGAM_64"], MACHO_MAGIC["FAT_CIGAM"]):
            print(f"ERROR: {file} is not a 64-bit Mach-O")
            print()
            return False, False

    result = subprocess.run(["codesign", "-dvvv", file], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    # stdout has the entitlements, stderr has the details
    if result.returncode != 0:
        if "not signed at all" not in result.stderr.decode():
            raise RuntimeError(f"codesign failed ({result.returncode}): {result.stderr.decode()}")

    entitlements = result.stdout.decode()
    binary_details = result.stderr.decode()

    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--verbose=4", "--deep", "--ignore-resources", file], capture_output=True, check=False
    )
    if result.returncode != 0:
        error_reason = result.stderr.decode().replace(f"{file}: ", "").splitlines()[0].strip()
        if result.returncode == 3:
            # We don't care about requirements
            pass
        elif "Signature=adhoc" in binary_details:
            # We will just resign it anyway
            pass
        # elif error_reason == "resource envelope is obsolete (custom omit rules)":
        #     # Known weird issue with Apple binaries
        #     pass
        elif error_reason == "invalid Info.plist (plist or signature have been modified)":
            # Usually from ramdisk binaries or bad copies, but they still work
            pass
        # elif error_reason == "unsealed contents present in the bundle root" and "Signature=adhoc" in binary_details:
        #     # Bundle was not properly deep signed, ignore
        #     pass
        # elif "is not signed at all" in error_reason:
        #     # This is fine, we will sign it
        #     return True, True
        else:
            # invalid signature (code or signature have been modified)
            print(f"ERROR: {file}: {error_reason}")
            print("If this file is patched or a new binary, please adhoc sign it.")
            print()
            return False, False

    if ": no signature" in binary_details:
        assert "{file}: no signature" in binary_details
        print(f"ERROR: {file} is not signed")
        print("It seems that this binary may have been signed by ldid. Please resign it with codesign, or pass -Cadhoc to ldid.")
        print()
        return False, False

    if "Authority=Dortania Root CA" in binary_details:
        # We have pushed a signed binary already to the repo.
        # This means that CI signing cannot handle this binary. Do not resign, use as is.
        return True, False

    if "Authority=Apple Root CA" in binary_details:
        # File is signed by Apple, and we have already checked that it is valid
        return True, False

    # Anything past here should be adhoc signed
    if "Signature=adhoc" not in binary_details:
        raise RuntimeError(f"Unknown signing authority: {binary_details}")

    if entitlements.strip():
        print(f"Warning: {file} has entitlements. We will preserve entitlements, but this is unusual.")

    return True, True


def sign_macho(file: Path):
    """
    Sign a macho
    """

    print(f"Signing: {file}")
    # driver side requires daemon identifier to be preserved
    metadata = "entitlements"
    if file == TARGET_DIR / "LegacyWiFi/Library/PrivilegedHelperTools/legacycoexd":
        metadata += ",identifier"
    subprocess.check_output(["codesign", "-f", "-s", IDENTITY, f"--preserve-metadata={metadata}", "--generate-entitlement-der", file])


if __name__ == "__main__":
    clean_unused()

    machos = get_machos()
    if not machos:
        print("No machos found!")
        sys.exit(1)
    machos_to_sign = []
    bundles_to_sign = {}
    all_valid = True
    for macho in machos:
        valid, needs_signing = signing_sanity_checks(macho)
        all_valid &= valid
        if needs_signing:
            bundle = bundle_for_macho(macho)
            if bundle is not None:
                if bundle not in bundles_to_sign:
                    bundles_to_sign[bundle] = bundle_executable(bundle)
                if macho == bundles_to_sign[bundle]:
                    continue
            machos_to_sign.append(macho)
    if not all_valid:
        sys.exit(1)

    for macho, magic in machos.items():
        thin_macho(macho, magic)

    # Tahoe Skylake only. Run after normal input validation and before the
    # normal packaging signature. Never change an input exempt from signing.
    skl = (TARGET_DIR / "12.5-25/System/Library/Extensions"
           / "AppleIntelSKLGraphicsMTLDriver.bundle/Contents/MacOS"
           / "AppleIntelSKLGraphicsMTLDriver")
    if skl not in machos_to_sign or skl.is_symlink():
        raise RuntimeError("Expected the Skylake development input in this build")
    skl.write_bytes(transform_build_input(skl.read_bytes()))

    for macho in machos_to_sign:
        sign_macho(macho)

    for bundle in sorted(bundles_to_sign):
        sign_macho(bundle)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", bundle], check=True)

    print("Done!")
