"""Local checks for a signed Cardstock xcarchive, before distribution signing."""
from pathlib import Path
import plistlib
import subprocess
import sys


def plist(path):
    return plistlib.loads(path.read_bytes())


def check(path):
    archive = plist(path / "Info.plist")["ApplicationProperties"]
    app = path / "Products" / archive["ApplicationPath"]
    mac = (app / "Contents").is_dir()
    contents = app / "Contents" if mac else app
    resources = contents / "Resources" if mac else app
    info = plist(contents / "Info.plist")
    bundle = info["CFBundleIdentifier"]
    version = (info["CFBundleShortVersionString"], info["CFBundleVersion"])
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    extensions = sorted((contents / "PlugIns").glob("*.appex"))
    identifiers = set()
    for target in [app, *extensions]:
        root = target / "Contents" if mac else target
        metadata = plist(root / "Info.plist")
        identifiers.add(metadata["CFBundleIdentifier"])
        assert (metadata["CFBundleShortVersionString"], metadata["CFBundleVersion"]) == version, target
        profile = root / ("embedded.provisionprofile" if mac else "embedded.mobileprovision")
        assert profile.is_file(), profile
        ent = plistlib.loads(subprocess.check_output(
            ["codesign", "-d", "--entitlements", "-", "--xml", target], stderr=subprocess.DEVNULL))
        assert info["CardstockAppGroup"] in ent["com.apple.security.application-groups"], target
        if mac:
            assert ent["com.apple.security.app-sandbox"], target
        if target == app:
            assert ent["com.apple.developer.icloud-container-environment"] == "Production"
            assert "iCloud." + bundle in ent["com.apple.developer.icloud-container-identifiers"]
            assert "CloudKit" in ent["com.apple.developer.icloud-services"]
    assert identifiers == {bundle, bundle + ".Share", bundle + ".Widgets"}, identifiers
    manifest = plist(resources / "PrivacyInfo.xcprivacy")
    assert manifest["NSPrivacyAccessedAPITypes"]
    assert any("ZIPFoundation" in str(p) for p in resources.rglob("PrivacyInfo.xcprivacy"))
    assert (path / "dSYMs" / (app.name + ".dSYM")).is_dir()
    print(path.name, bundle, *version, archive["SigningIdentity"].split(":")[0], "OK")


if __name__ == "__main__":
    if len(sys.argv) < 2 or not __debug__:
        sys.exit("Run python3 script/check_archive.py PATH.xcarchive [...] without -O")
    for arg in sys.argv[1:]:
        check(Path(arg))
