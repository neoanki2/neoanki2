#!/usr/bin/env python3
"""Verified cleanup after a successful release.

Preserves production symbols and receipts first, then removes the release's
disposable build outputs. Every check runs before anything is deleted.
"""
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / ".build/releases"
FINAL = {"published", "submitted", "available"}
ARCHIVE = "production-symbols.tar.gz"
RETAINED = ["release.json", "release-state.json", "mac-upgrade.json", "production-symbols.json", ARCHIVE,
            "local-validation.json", "remote-assets-verification.json", "homebrew-build.log",
            "ios/release.json", "mac/release.json"]
UUID = re.compile(r"^UUID: ([0-9A-Fa-f-]+) \(([^)]+)\)", re.M)


class CleanupError(RuntimeError):
    pass


def run(args, env=None):
    """Same contract as release.run for captured commands: stripped stdout or an error."""
    result = subprocess.run([str(a) for a in args], env=env, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or str(args[0]) + " failed")
    return result.stdout.strip()


def require(condition, message):
    if not condition:
        raise CleanupError(message)


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path, value):
    temporary = Path(str(path) + ".tmp")
    temporary.write_text(json.dumps(value, indent=2) + "\n")
    temporary.replace(path)


def read_json(path):
    return json.loads(Path(path).read_text())


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def log(directory, message):
    with (directory / "cleanup.log").open("a") as stream:
        stream.write(now() + " " + message + "\n")


def info(bundle):
    mac = bundle / "Contents/Info.plist"
    with (mac if mac.exists() else bundle / "Info.plist").open("rb") as stream:
        return plistlib.load(stream), mac.exists()


def executable(bundle):
    values, mac = info(bundle)
    return (bundle / "Contents/MacOS" if mac else bundle) / values["CFBundleExecutable"]


def uuids(run, path):
    found = [list(match) for match in UUID.findall(run(["dwarfdump", "--uuid", str(path)]))]
    require(found, f"dwarfdump reported no UUIDs for {path}")
    return found


def allocated(path):
    total, seen = 0, set()
    items = [path] if not path.is_dir() or path.is_symlink() else \
        [path] + [Path(root) / name for root, dirs, files in os.walk(path) for name in dirs + files]
    for item in items:
        status = os.lstat(item)
        if (status.st_dev, status.st_ino) not in seen:
            seen.add((status.st_dev, status.st_ino))
            total += status.st_blocks * 512
    return total


def check_state(directory, state):
    """Return the verified iPhone receipt path; raise unless the release is fully delivered."""
    require(state.get("complete") is True and not state.get("abandoned"), "release is not successfully complete")
    selected = state.get("selected") or []
    require(selected, "release state selects no channels")
    for channel in selected:
        status = state.get("phases", {}).get(channel, {}).get("status")
        require(status in FINAL, f"{channel} is {status or 'missing'}, not published or submitted")
    phone = state.get("local_iphone") or {}
    require(phone.get("status") == "installed" and phone.get("installation_verified") is True,
            "the iPhone installation is not verified")
    receipt_path = Path(phone.get("receipt") or "/nonexistent")
    require(receipt_path.is_file(), "the iPhone deployment receipt is missing")
    receipt = read_json(receipt_path)
    require(receipt.get("installedVersionVerified") is True and receipt.get("version") == phone.get("version")
            and receipt.get("build") == phone.get("build"), "the iPhone receipt does not match the checkpoint")
    app = receipt_path.parent / "NeoAnki2.app"
    if app.exists():
        require(sha(executable(app)) == receipt.get("executableSHA256"),
                "the iPhone app executable does not match its deployment receipt")
    if "homebrew" in selected:
        mac = state.get("local_mac") or {}
        require(mac.get("status") == "upgraded" and mac.get("version") == state["version"]
                and mac.get("build") == state["build"], "the local Mac upgrade is not verified")
        mac_receipt = Path(mac.get("receipt") or "/nonexistent")
        require(mac_receipt.is_file(), "the local Mac upgrade receipt is missing")
        saved = read_json(mac_receipt)
        require(saved.get("version") == state["version"] and saved.get("build") == state["build"],
                "the local Mac upgrade receipt does not match the release")
    return receipt_path


def verify_dmg(directory, state, github_assets):
    phase = state["phases"]["homebrew"]
    name = phase.get("artifact") or f"NeoAnki2-{state['version']}-mac-universal.dmg"
    expected = phase.get("artifact_sha256")
    require(expected, "the Homebrew receipt records no artifact digest")
    sums = directory / "homebrew" / (name + ".sha256")
    require(sums.is_file() and sums.read_text().split()[:1] == [expected], "the DMG checksum file does not match")
    asset = next((a for a in github_assets(state["version"]) if a.get("name") == name), None)
    require(asset and asset.get("digest") == "sha256:" + expected,
            "the published DMG asset digest does not match the release receipt")
    dmg = directory / "homebrew" / name
    if dmg.exists():
        require(sha(dmg) == expected, "the local DMG does not match the release receipt")
    asset_id = (asset.get("apiUrl") or "").rsplit("/", 1)[-1]
    write_json(directory / "remote-assets-verification.json", {
        "version": state["version"], "filename": name,
        "asset_id": int(asset_id) if asset_id.isdigit() else asset.get("id"), "sha256": expected})
    return dmg


def check_worktree(run, source, revision):
    """Return ignored entries after proving the pinned worktree is clean at the release revision."""
    require((source / ".git").is_file(), f"{source} is not a linked Git worktree")
    require(run(["git", "-C", str(source), "rev-parse", "HEAD"]) == revision,
            "the source worktree is not at the release revision")
    require(run(["git", "-C", str(source), "status", "--porcelain", "--untracked-files=all"]) == "",
            "the source worktree has modified or untracked files")
    ignored = run(["git", "-C", str(source), "status", "--porcelain", "--ignored", "--untracked-files=normal"])
    return [line[3:] for line in ignored.splitlines() if line.startswith("!! ")]


def products(directory, state, iphone_dir, ipa_root, mac_app):
    """(name, dSYM candidates, shipped bundle); the first candidate is the product's own symbols."""
    source, selected = directory / "source", state["selected"]
    archived = directory / "ios/NeoAnki2.xcarchive/dSYMs"
    found = []
    if "homebrew" in selected:
        found.append(("homebrew", [source / ".build/release-universal/out/Products/Release/NeoAnki2.dSYM"], mac_app))
    if "mac" in selected:
        found.append(("mac-store", [source / ".build/out/Products/Release/NeoAnki2.dSYM"],
                      directory / "mac/export/NeoAnki2.app"))
    if "ios" in selected:
        app = ipa_root / "Payload/NeoAnki2.app" if ipa_root else None
        found += [("ios-store", [archived / "NeoAnki2.app.dSYM"], app),
                  ("ios-store-widget", [archived / "NeoAnki2Widget.appex.dSYM"],
                   app and app / "PlugIns/NeoAnki2Widget.appex")]
    if iphone_dir:
        # A separate ad hoc build keeps its own DerivedData; an iPhone app signed
        # from the Store archive matches the archive's dSYMs instead.
        built, app = iphone_dir / "DerivedData/Build/Products/Release-iphoneos", iphone_dir / "NeoAnki2.app"
        found += [("iphone-ad-hoc", [built / "NeoAnki2.app.dSYM", archived / "NeoAnki2.app.dSYM"], app),
                  ("iphone-ad-hoc-widget", [built / "NeoAnki2Widget.appex.dSYM",
                                            archived / "NeoAnki2Widget.appex.dSYM"],
                   app / "PlugIns/NeoAnki2Widget.appex")]
    return found


def verify_product(run, name, candidates, bundle):
    """Return (record, path to archive) or None when nothing of this product remains."""
    if bundle is None or not bundle.exists():
        require(not candidates[0].exists(), f"{name} symbols exist but its shipped executable is missing")
        return None
    shipped = executable(bundle)
    expected = uuids(run, shipped)
    record = {"uuids": expected, "executable_sha256": sha(shipped)}
    present = [path for path in candidates if path.exists()]
    for path in present:
        if sorted(uuids(run, path)) == sorted(expected):
            return dict(record, matching_symbols=True), path
    require(not present, f"{name} dSYM UUIDs do not match the shipped executable")
    # Without matching symbols, keep the exact shipped executable instead.
    return dict(record, matching_symbols=False), shipped


def tree_hashes(root):
    return {str(Path(base, name).relative_to(root)): sha(Path(base, name))
            for base, _, files in os.walk(root, followlinks=True) for name in files}


def build_symbols(directory, run, verified, scratch):
    staging, added, records = scratch / "staging", {}, {}
    staging.mkdir()
    for name, (record, path) in verified:
        if path.resolve() not in added:
            relative = f"{name}/{path.name}"
            (staging / name).mkdir()
            os.symlink(path.resolve(), staging / relative)
            added[path.resolve()] = relative
        records[name] = dict(record, archive_path=added[path.resolve()])
    archive, temporary = directory / ARCHIVE, directory / (ARCHIVE + ".tmp")
    env = dict(os.environ, COPYFILE_DISABLE="1")
    run(["tar", "-czhf", str(temporary), "-C", str(staging)] + sorted({r.split("/")[0] for r in added.values()}),
        env=env)
    files = tree_hashes(staging)
    extracted = scratch / "extracted"
    extracted.mkdir()
    with tarfile.open(temporary) as stream:
        members = stream.getmembers()
        for member in members:
            parts = Path(member.name).parts
            require(not member.name.startswith("/") and ".." not in parts and (member.isfile() or member.isdir()),
                    f"unexpected symbols archive entry {member.name}")
            require(not any(part.startswith("._") for part in parts), f"AppleDouble entry {member.name} in archive")
        stream.extractall(extracted, members)
    require(files and tree_hashes(extracted) == files, "the extracted symbols archive does not match its sources")
    temporary.replace(archive)
    value = {"archive": ARCHIVE, "sha256": sha(archive), "files": files, "products": records, "verified": True}
    write_json(directory / "production-symbols.json", value)
    return value


def verify(directory, state, run, github_assets, mac_app, iphone_dir, scratch):
    """Run every artifact check and preserve symbols; return the ordered removal plan."""
    selected, version = state["selected"], state["version"]
    source = directory / "source"
    plan = [source] if source.exists() else []
    if source.exists():
        ignored = check_worktree(run, source, state["revision"])
        log(directory, f"source worktree clean at {state['revision']}; ignored entries: {', '.join(ignored) or 'none'}")
    if "homebrew" in selected:
        require(mac_app.exists(), f"{mac_app} is not installed")
        values, _ = info(mac_app)
        require(values.get("CFBundleShortVersionString") == version and values.get("CFBundleVersion") == state["build"],
                f"{mac_app} is not the released {version} ({state['build']})")
    packages = {"ios": directory / "ios/export/NeoAnki2.ipa", "mac": directory / "mac/export/NeoAnki2.pkg"}
    for channel, package in packages.items():
        if channel in selected and package.exists():
            require(sha(package) == state["phases"][channel].get("package_sha256"),
                    f"{package.name} does not match the {channel} upload receipt")
    dmg = verify_dmg(directory, state, github_assets) if "homebrew" in selected else None
    ipa_root = None
    if "ios" in selected and packages["ios"].exists():
        ipa_root = scratch / "ipa"
        with zipfile.ZipFile(packages["ios"]) as archive:
            archive.extractall(ipa_root)
    verified = []
    for name, candidates, bundle in products(directory, state, iphone_dir, ipa_root, mac_app):
        result = verify_product(run, name, candidates, bundle)
        if result:
            verified.append((name, result))
    if verified:
        symbols = build_symbols(directory, run, verified, scratch)
        log(directory, f"verified {len(verified)} products; {ARCHIVE} {symbols['sha256']}")
    disposable = []
    if "ios" in selected:
        disposable += ["ios/derived-data", "ios/NeoAnki2.xcarchive", "ios/export/NeoAnki2.ipa"]
    if "mac" in selected:
        disposable += ["mac/derived-data", "mac/NeoAnki2.xcarchive", "mac/export/NeoAnki2.app",
                       "mac/export/NeoAnki2.pkg"]
    paths = [directory / p for p in disposable]
    if iphone_dir:
        paths += [iphone_dir / "DerivedData", iphone_dir / "NeoAnki2.app"]
    paths += [dmg] if dmg else []
    return plan + [path for path in paths if os.path.lexists(path)]


def remove(directory, run, state, path):
    if path == directory / "source":
        check_worktree(run, path, state["revision"])
        run(["git", "-C", str(directory), "worktree", "remove", "--force", str(path)])
    elif path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink()
    require(not os.path.lexists(path), f"{path} still exists after removal")


def retained(directory, receipts):
    receipts = [p.resolve() for p in receipts]
    names = RETAINED + [str(p.relative_to(directory)) for p in receipts if directory in p.parents]
    return {name: sha(directory / name) for name in dict.fromkeys(names) if (directory / name).is_file()}


def cleanup(directory, state, *, run, github_assets, installed_mac_app=Path("/Applications/NeoAnki2.app")):
    """Verify, preserve and remove one release's disposable outputs; return the cleanup.json content.

    The caller must hold .build/releases/release.lock.
    """
    directory = Path(directory).resolve()
    record_path = directory / "cleanup.json"
    record = read_json(record_path) if record_path.exists() else {}
    if record.get("status") == "complete":
        return record
    receipt = check_state(directory, state)
    iphone_dir = receipt.parent if receipt.parent.parent.resolve() == directory else None
    if record.get("status") != "removing":
        log(directory, f"cleanup of {state['version']} started")
        with tempfile.TemporaryDirectory() as scratch:
            plan = verify(directory, state, run, github_assets, Path(installed_mac_app), iphone_dir, Path(scratch))
        record = {"status": "removing", "started_at": now(), "planned_paths": [str(p) for p in plan],
                  "free_bytes_before": shutil.disk_usage(directory).free, "removed_paths": []}
        write_json(record_path, record)
    else:
        # Resume an interrupted removal; its verification already ran and was recorded.
        symbols = directory / "production-symbols.json"
        require(not symbols.exists() or read_json(symbols)["sha256"] == sha(directory / ARCHIVE),
                "the preserved symbols archive changed since verification")
        log(directory, "resuming interrupted removal")
    for text in record["planned_paths"]:
        path = Path(text)
        if os.path.lexists(path):
            size = allocated(path)
            remove(directory, run, state, path)
            record["removed_paths"].append({"path": text, "allocated_bytes": size})
            write_json(record_path, record)
            log(directory, f"removed {text} ({size} bytes)")
    mac = state.get("local_mac") or {}
    receipts = [receipt] + ([Path(mac["receipt"])] if mac.get("receipt") else [])
    result = {
        "status": "complete",
        "completed_at": now(),
        "source_revision": state["revision"],
        "local_mac_verified": True if "homebrew" in state["selected"] else None,
        "local_iphone_verified": True,
        "reclaimed_bytes": sum(item["allocated_bytes"] for item in record["removed_paths"]),
        "filesystem_free_bytes_delta": shutil.disk_usage(directory).free - record["free_bytes_before"],
        "removed_paths": record["removed_paths"],
        "retained_file_hashes": retained(directory, receipts),
    }
    write_json(record_path, result)
    log(directory, f"cleanup complete: removed {len(result['removed_paths'])} paths, "
                   f"{result['reclaimed_bytes']} allocated bytes")
    return result


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1:
        print("usage: release_cleanup.py VERSION", file=sys.stderr)
        return 2
    directory = WORK / argv[0]
    try:
        state = read_json(directory / "release.json")
        require(state.get("version") == argv[0], "release.json does not belong to " + argv[0])
        with (WORK / "release.lock").open("w") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise CleanupError("another release command holds .build/releases/release.lock")

            def assets(version):
                return json.loads(run(["gh", "release", "view", "v" + version, "--repo", state["repository"],
                                       "--json", "assets"]))["assets"]
            result = cleanup(directory, state, run=run, github_assets=assets)
    except (CleanupError, OSError, RuntimeError, KeyError, ValueError) as error:
        print("Cleanup refused: " + str(error), file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
