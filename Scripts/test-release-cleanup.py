#!/usr/bin/env python3
"""Headless post-release cleanup tests with fake dwarfdump, git and GitHub."""
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).parent))
import release_cleanup as cleanup_module

VERSION, BUILD, REVISION = "1.0.500", "500", "a" * 40
DMG = f"NeoAnki2-{VERSION}-mac-universal.dmg"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def binary(*uuids):
    """Fake Mach-O: the fake dwarfdump reads UUID/architecture lines from it."""
    return "".join(f"UUID {uuid} {arch}\n" for uuid, arch in uuids).encode()


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    return path


def bundle(path, name, data, mac=False, version=VERSION):
    values = {"CFBundleExecutable": name, "CFBundleShortVersionString": version, "CFBundleVersion": BUILD}
    write(path / ("Contents/Info.plist" if mac else "Info.plist"), plistlib.dumps(values))
    return write(path / ("Contents/MacOS" if mac else "") / name, data)


def dsym(path, name, data):
    write(path / "Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "com.apple.xcode.dsym." + name}))
    write(path / "Contents/Resources/DWARF" / name, data)
    write(path / "Contents/Resources/Relocations/aarch64" / (name + ".yml"), "relocations")


class Fake:
    def __init__(self):
        self.calls = []

    def __call__(self, args, env=None):
        args = [str(a) for a in args]
        self.calls.append(args)
        if args[0] == "dwarfdump":
            path = Path(args[2])
            if path.is_dir():
                path = next((path / "Contents/Resources/DWARF").iterdir())
            return "\n".join(f"UUID: {line.split()[1]} ({line.split()[2]}) {args[2]}"
                             for line in path.read_text().splitlines())
        if args[0] == "tar":
            assert env and env.get("COPYFILE_DISABLE") == "1"
            return subprocess.run(args, env=env, check=True, capture_output=True, text=True).stdout.strip()
        if args[:2] == ["git", "-C"] and args[3:] == ["rev-parse", "HEAD"]:
            return REVISION
        if args[:2] == ["git", "-C"] and args[3] == "status":
            return "!! .build/" if "--ignored" in args else ""
        if args[:2] == ["git", "-C"] and args[3:6] == ["worktree", "remove", "--force"]:
            shutil.rmtree(args[6])
            return ""
        raise AssertionError(f"unexpected command {args}")


class ReleaseCleanupTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name).resolve()
        self.directory = self.root / VERSION
        self.mac_app = self.root / "Applications/NeoAnki2.app"
        self.run_fake = Fake()
        self.dmg_digest = None

    def tearDown(self):
        self.temporary.cleanup()

    def make_release(self, selected=("ios", "mac", "homebrew"), ad_hoc_build=True):
        d, phases = self.directory, {}
        source = d / "source"
        write(source / ".git", "gitdir: elsewhere\n")
        write(source / "README.md", "pinned source")
        ios_app, ios_widget = binary(("1111-AAAA", "arm64")), binary(("2222-AAAA", "arm64"))
        if "ios" in selected:
            dsym(d / "ios/NeoAnki2.xcarchive/dSYMs/NeoAnki2.app.dSYM", "NeoAnki2", ios_app)
            dsym(d / "ios/NeoAnki2.xcarchive/dSYMs/NeoAnki2Widget.appex.dSYM", "NeoAnki2Widget", ios_widget)
            write(d / "ios/derived-data/cache", "x" * 5000)
            write(d / "ios/release.json", "{}")
            ipa = d / "ios/export/NeoAnki2.ipa"
            ipa.parent.mkdir(parents=True)
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/NeoAnki2.app/Info.plist", plistlib.dumps({"CFBundleExecutable": "NeoAnki2"}))
                archive.writestr("Payload/NeoAnki2.app/NeoAnki2", ios_app)
                archive.writestr("Payload/NeoAnki2.app/PlugIns/NeoAnki2Widget.appex/Info.plist",
                                 plistlib.dumps({"CFBundleExecutable": "NeoAnki2Widget"}))
                archive.writestr("Payload/NeoAnki2.app/PlugIns/NeoAnki2Widget.appex/NeoAnki2Widget", ios_widget)
            phases["ios"] = {"status": "submitted", "package_sha256": digest(ipa.read_bytes())}
        if "mac" in selected:
            store = binary(("3333-AAAA", "arm64"), ("3333-BBBB", "x86_64"))
            dsym(source / ".build/out/Products/Release/NeoAnki2.dSYM", "NeoAnki2", store)
            bundle(d / "mac/export/NeoAnki2.app", "NeoAnki2", store, mac=True)
            write(d / "mac/derived-data/cache", "cache")
            write(d / "mac/NeoAnki2.xcarchive/Info.plist", "archive")
            pkg = write(d / "mac/export/NeoAnki2.pkg", "pkg")
            phases["mac"] = {"status": "submitted", "package_sha256": digest(pkg.read_bytes())}
        if "homebrew" in selected:
            developer_id = binary(("4444-AAAA", "arm64"), ("4444-BBBB", "x86_64"))
            dsym(source / ".build/release-universal/out/Products/Release/NeoAnki2.dSYM", "NeoAnki2", developer_id)
            bundle(self.mac_app, "NeoAnki2", developer_id, mac=True)
            dmg = write(d / "homebrew" / DMG, "dmg image")
            self.dmg_digest = digest(dmg.read_bytes())
            write(d / "homebrew" / (DMG + ".sha256"), f"{self.dmg_digest}  {DMG}\n")
            write(d / "mac-upgrade.json", json.dumps({"version": VERSION, "build": BUILD}))
            phases["homebrew"] = {"status": "published", "artifact": DMG, "artifact_sha256": self.dmg_digest}
        phone = d / "iphone-1"
        if ad_hoc_build:
            phone_app, phone_widget = binary(("5555-AAAA", "arm64")), binary(("6666-AAAA", "arm64"))
            built = phone / "DerivedData/Build/Products/Release-iphoneos"
            dsym(built / "NeoAnki2.app.dSYM", "NeoAnki2", phone_app)
            dsym(built / "NeoAnki2Widget.appex.dSYM", "NeoAnki2Widget", phone_widget)
        else:
            phone_app, phone_widget = ios_app, ios_widget
        executable = bundle(phone / "NeoAnki2.app", "NeoAnki2", phone_app)
        bundle(phone / "NeoAnki2.app/PlugIns/NeoAnki2Widget.appex", "NeoAnki2Widget", phone_widget)
        receipt = write(phone / "deployment.json", json.dumps({
            "version": VERSION, "build": BUILD, "installedVersionVerified": True,
            "executableSHA256": digest(executable.read_bytes())}))
        for name in ("release-state.json", "local-validation.json", "homebrew-build.log"):
            write(d / name, name)
        self.state = {
            "version": VERSION, "build": BUILD, "revision": REVISION, "repository": "owner/repo",
            "complete": True, "selected": list(selected), "phases": phases,
            "local_iphone": {"status": "installed", "installation_verified": True, "version": VERSION,
                             "build": BUILD, "receipt": str(receipt)}}
        if "homebrew" in selected:
            self.state["local_mac"] = {"status": "upgraded", "version": VERSION, "build": BUILD,
                                       "receipt": str(d / "mac-upgrade.json")}
        write(d / "release.json", json.dumps(self.state))

    def assets(self, version):
        self.assertEqual(version, VERSION)
        return [{"name": DMG, "digest": "sha256:" + (self.dmg_digest or ""), "id": "RA_node",
                 "apiUrl": "https://api.github.com/repos/owner/repo/releases/assets/926963503"}]

    def clean(self, assets=None):
        return cleanup_module.cleanup(self.directory, self.state, run=self.run_fake,
                                      github_assets=assets or self.assets, installed_mac_app=self.mac_app)

    def snapshot(self):
        return sorted(str(p.relative_to(self.root)) for p in self.root.rglob("*")
                      if not p.name.startswith("cleanup") and p.name != "remote-assets-verification.json")

    def test_all_channel_release_preserves_symbols_then_removes_disposable_outputs(self):
        self.make_release()
        result = self.clean()
        removed = [str(Path(item["path"]).relative_to(self.directory)) for item in result["removed_paths"]]
        self.assertEqual(removed, ["source", "ios/derived-data", "ios/NeoAnki2.xcarchive", "ios/export/NeoAnki2.ipa",
                                   "mac/derived-data", "mac/NeoAnki2.xcarchive", "mac/export/NeoAnki2.app",
                                   "mac/export/NeoAnki2.pkg", "iphone-1/DerivedData", "iphone-1/NeoAnki2.app",
                                   "homebrew/" + DMG])
        for item in result["removed_paths"]:
            self.assertFalse(Path(item["path"]).exists())
            self.assertGreater(item["allocated_bytes"], 0)
        self.assertEqual(result["status"], "complete")
        self.assertEqual(result["source_revision"], REVISION)
        self.assertTrue(result["local_mac_verified"] and result["local_iphone_verified"])
        self.assertEqual(result["reclaimed_bytes"], sum(i["allocated_bytes"] for i in result["removed_paths"]))
        self.assertIn("filesystem_free_bytes_delta", result)
        self.assertEqual(json.loads((self.directory / "cleanup.json").read_text()), result)
        symbols = json.loads((self.directory / "production-symbols.json").read_text())
        self.assertTrue(symbols["verified"])
        self.assertEqual(set(symbols["products"]), {"homebrew", "mac-store", "ios-store", "ios-store-widget",
                                                    "iphone-ad-hoc", "iphone-ad-hoc-widget"})
        self.assertTrue(all(p["matching_symbols"] for p in symbols["products"].values()))
        self.assertEqual(symbols["products"]["homebrew"]["uuids"], [["4444-AAAA", "arm64"], ["4444-BBBB", "x86_64"]])
        self.assertIn("homebrew/NeoAnki2.dSYM/Contents/Resources/DWARF/NeoAnki2", symbols["files"])
        self.assertIn("iphone-ad-hoc-widget/NeoAnki2Widget.appex.dSYM/Contents/Info.plist", symbols["files"])
        archive = self.directory / "production-symbols.tar.gz"
        self.assertEqual(symbols["sha256"], digest(archive.read_bytes()))
        with tarfile.open(archive) as stream:
            members = stream.getmembers()
        self.assertFalse([m.name for m in members if Path(m.name).name.startswith("._")])
        self.assertEqual({m.name for m in members if m.isfile()}, set(symbols["files"]))
        remote = json.loads((self.directory / "remote-assets-verification.json").read_text())
        self.assertEqual(remote, {"version": VERSION, "filename": DMG, "asset_id": 926963503,
                                  "sha256": self.dmg_digest})
        for name in ("release.json", "iphone-1/deployment.json", "mac-upgrade.json", "production-symbols.json",
                     "production-symbols.tar.gz", "remote-assets-verification.json", "ios/release.json"):
            self.assertEqual(result["retained_file_hashes"][name], digest((self.directory / name).read_bytes()))
        self.assertTrue((self.directory / "homebrew" / (DMG + ".sha256")).exists())
        self.assertTrue(self.mac_app.exists())
        self.assertIn("cleanup complete", (self.directory / "cleanup.log").read_text())

    def test_dmg_digest_mismatch_refuses_without_deleting(self):
        self.make_release()
        before = self.snapshot()
        wrong = lambda version: [dict(a, digest="sha256:" + "0" * 64) for a in self.assets(version)]
        with self.assertRaisesRegex(cleanup_module.CleanupError, "published DMG asset digest"):
            self.clean(wrong)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.directory / "cleanup.json").exists())
        self.assertFalse([c for c in self.run_fake.calls if "remove" in c])

    def test_unverified_iphone_installation_refuses_before_any_command(self):
        self.make_release()
        self.state["local_iphone"]["status"] = "prepared"
        before = self.snapshot()
        with self.assertRaisesRegex(cleanup_module.CleanupError, "iPhone installation is not verified"):
            self.clean()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.run_fake.calls, [])

    def test_symbol_mismatch_refuses_without_deleting(self):
        self.make_release()
        write(self.directory / "source/.build/out/Products/Release/NeoAnki2.dSYM/Contents/Resources/DWARF/NeoAnki2",
              binary(("9999-AAAA", "arm64")))
        before = self.snapshot()
        with self.assertRaisesRegex(cleanup_module.CleanupError, "mac-store dSYM UUIDs"):
            self.clean()
        self.assertEqual(self.snapshot(), before)

    def test_ios_only_release_with_iphone_signed_from_store_archive(self):
        self.make_release(selected=("ios",), ad_hoc_build=False)
        result = self.clean()
        removed = [str(Path(item["path"]).relative_to(self.directory)) for item in result["removed_paths"]]
        self.assertEqual(removed, ["source", "ios/derived-data", "ios/NeoAnki2.xcarchive",
                                   "ios/export/NeoAnki2.ipa", "iphone-1/NeoAnki2.app"])
        self.assertIsNone(result["local_mac_verified"])
        self.assertFalse(self.mac_app.exists())
        self.assertFalse((self.directory / "remote-assets-verification.json").exists())
        products = json.loads((self.directory / "production-symbols.json").read_text())["products"]
        self.assertEqual(set(products), {"ios-store", "ios-store-widget", "iphone-ad-hoc", "iphone-ad-hoc-widget"})
        self.assertEqual(products["iphone-ad-hoc"]["archive_path"], "ios-store/NeoAnki2.app.dSYM")
        self.assertEqual(products["iphone-ad-hoc"]["uuids"], products["ios-store"]["uuids"])
        with tarfile.open(self.directory / "production-symbols.tar.gz") as stream:
            self.assertEqual({Path(n).parts[0] for n in stream.getnames()}, {"ios-store", "ios-store-widget"})

    def test_completed_cleanup_is_idempotent(self):
        self.make_release()
        first = self.clean()
        calls = len(self.run_fake.calls)
        self.assertEqual(self.clean(), first)
        self.assertEqual(len(self.run_fake.calls), calls)

    def test_interrupted_removal_resumes_without_reverification(self):
        self.make_release()
        original = cleanup_module.remove
        def interrupt(directory, run, state, path):
            if path.name == "NeoAnki2.pkg":
                raise OSError("interrupted")
            original(directory, run, state, path)
        cleanup_module.remove = interrupt
        try:
            with self.assertRaises(OSError):
                self.clean()
        finally:
            cleanup_module.remove = original
        self.assertEqual(json.loads((self.directory / "cleanup.json").read_text())["status"], "removing")
        self.run_fake.calls.clear()
        result = self.clean()
        self.assertEqual(len(result["removed_paths"]), 11)
        self.assertFalse([c for c in self.run_fake.calls if c[0] == "dwarfdump"])


if __name__ == "__main__":
    unittest.main()
