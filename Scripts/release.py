#!/usr/bin/env python3
"""One resumable, change-aware release for iOS, Mac App Store and Homebrew."""
import argparse
import base64
import concurrent.futures
import copy
import datetime as dt
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import threading
import tempfile
import time
from types import SimpleNamespace

from release_app_store import AppStorePublisher, Pending, listing, version_state
from release_cleanup import cleanup as clean_release
from release_plan import AppInputs, next_version, plan, tree, version_tuple

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / ".build/releases"
STATE_ASSET = "release-state.json"
# Posted by Scripts/post-local-validation.sh after the pre-push checks pass.
VALIDATION_CONTEXT = "Local validation"
# Apple processing takes minutes to hours. The command returns once the
# uploads and local installs are done; a detached run of this controller waits
# up to this long, submits the Store builds, and cleans up.
PUBLICATION_WAIT_SECONDS = 6 * 60 * 60
PUBLICATION_POLL_SECONDS = 30
SIGNING = Path.home() / "Library/Application Support/NeoAnki2 Signing"
TAP = "neoanki2/homebrew-tap"
CASK = "neoanki2/tap/neoanki2"
MAC_APP = Path("/Applications/NeoAnki2.app")


def run(args, cwd=None, log=None, env=None, check=True, live=False):
    cwd = ROOT if cwd is None else cwd
    if log:
        with Path(log).open("wb") as stream:
            if live:
                with subprocess.Popen(args, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
                    for line in process.stdout:
                        stream.write(line)
                        stream.flush()
                        print(line.decode(errors="replace"), end="", flush=True)
                    result = subprocess.CompletedProcess(args, process.wait())
            else:
                result = subprocess.run(args, cwd=cwd, env=env, stdout=stream, stderr=subprocess.STDOUT)
        if check and result.returncode:
            raise RuntimeError(f"{args[0]} failed; see {log}")
        return result
    result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True)
    if check and result.returncode:
        # Never echo authentication commands or private key arguments.
        raise RuntimeError(result.stderr.strip() or args[0] + " failed")
    return result.stdout.strip() if check else result


def module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class GitHub:
    def __init__(self):
        run(["gh", "auth", "status"])
        self.repository = run(["gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"])
        self.published_checkpoints = {}

    def api(self, path, method="GET", body=None):
        args = ["gh", "api", "repos/" + self.repository + "/" + path, "--method", method]
        if body is not None:
            # Structured JSON on stdin preserves newlines and avoids shell interpolation.
            result = subprocess.run(args + ["--input", "-"], input=json.dumps(body),
                                    capture_output=True, text=True)
            if result.returncode:
                raise RuntimeError(result.stderr.strip())
            return json.loads(result.stdout) if result.stdout.strip() else None
        return json.loads(run(args))

    def history(self):
        releases = json.loads(run(["gh", "release", "list", "--repo", self.repository,
                                   "--limit", "1000", "--json", "tagName,isDraft"]))
        numbered = []
        for item in releases:
            try:
                version_tuple(item["tagName"])
            except ValueError:
                continue
            numbered.append(item)
        return sorted(numbered, key=lambda r: version_tuple(r["tagName"]), reverse=True)

    def baseline(self):
        baseline = json.loads((ROOT / ".release/baseline.json").read_text())
        history = self.history()
        if history:
            tag = history[0]["tagName"]
            info = json.loads(run(["gh", "release", "view", tag, "--repo", self.repository,
                                   "--json", "assets,targetCommitish,isDraft"]))
            if any(a["name"] == STATE_ASSET for a in info["assets"]):
                result = subprocess.run(["gh", "release", "download", tag, "--repo", self.repository,
                                         "--pattern", STATE_ASSET, "--output", "-"], capture_output=True)
                if result.returncode:
                    raise RuntimeError("Could not read the canonical release checkpoint")
                baseline = json.loads(result.stdout)
                if baseline.get("schema_version") != 1 or baseline.get("revision") != info["targetCommitish"]:
                    raise RuntimeError("Release checkpoint schema or source identity is invalid")
            elif version_tuple(tag) > version_tuple(baseline["version"]):
                raise RuntimeError("Latest release has no unified checkpoint; migrate .release/baseline.json first")
        return baseline, history

    def fetch_main(self):
        # GitHub access always uses the authenticated CLI. Source integration
        # prepares local main before publication; no network Git fetch is needed.
        return self.api("git/ref/heads/main")["object"]["sha"]

    def main_source(self):
        # Source integration happens before this command, through the release
        # skill. Never turn a main invocation into an unmerged release branch.
        if run(["git", "branch", "--show-current"]) != "main":
            raise ValueError("Merge release changes first, then run ./Scripts/release.sh from main")
        if run(["git", "status", "--porcelain"]):
            raise ValueError("Commit and merge local changes before releasing from a clean main checkout")
        revision = run(["git", "rev-parse", "HEAD"])
        if revision != self.fetch_main():
            raise ValueError("Update the clean main checkout to remote main before releasing")
        return revision

    def verify_release_source(self, state):
        if state.get("source_origin") != "main" or state.get("branch") != "main":
            raise ValueError("This candidate was not prepared from main after merge; preserve its history "
                             "and prepare a new release from main instead of resuming publication")
        remote = self.fetch_main()
        if remote != state["revision"]:
            comparison = self.api("compare/" + state["revision"] + "..." + remote)
            if comparison.get("status") not in ("ahead", "identical"):
                raise ValueError("Release source is not contained in remote main; publication blocked")

    def unit_validation(self, revision):
        """Find the pre-push validation that passed for the exact release tree.

        Scripts/githooks/pre-push is the only run of the unit gate. It records a
        pass as the "Local validation" status on the pull request's head commit.
        """
        tree_id = run(["git", "rev-parse", revision + "^{tree}"])
        for pr in self.api(f"commits/{revision}/pulls"):
            if (not pr.get("merged_at") or pr.get("merge_commit_sha") != revision
                    or pr["base"]["ref"] != "main"):
                continue
            head = pr["head"]["sha"]
            if not re.fullmatch(r"[0-9a-f]{40}", head):
                continue
            # Statuses are newest first; only the latest one for the context counts.
            statuses = self.api(f"commits/{head}/statuses?per_page=100")
            latest = next((s for s in statuses if s.get("context") == VALIDATION_CONTEXT), None)
            if not latest or latest.get("state") != "success":
                continue
            if self.api(f"git/commits/{head}")["tree"]["sha"] != tree_id:
                continue
            return {"revision": revision, "tree": tree_id, "pull_request": pr["number"], "head": head,
                    "status": latest["id"], "url": pr["html_url"]}
        return None

    def reserve(self, state):
        self.verify_release_source(state)
        tag = "v" + state["version"]
        # Creating a Git ref is atomic even before the draft is published.
        # Another machine cannot reserve this version for a different source.
        refs = [r for r in self.api("git/matching-refs/tags/" + tag) if r["ref"] == "refs/tags/" + tag]
        if refs and refs[0]["object"]["sha"] != state["revision"]:
            raise RuntimeError("Another source reserved " + tag)
        if not refs:
            self.api("git/refs", "POST", {"ref": "refs/tags/" + tag, "sha": state["revision"]})
        existing = run(["gh", "release", "view", tag, "--repo", self.repository,
                        "--json", "targetCommitish"], check=False)
        if existing.returncode:
            run(["gh", "release", "create", tag, "--repo", self.repository, "--draft", "--verify-tag",
                 "--target", state["revision"], "--title", "NeoAnki2 " + state["version"],
                 "--notes", state["notes"]])
        elif json.loads(existing.stdout)["targetCommitish"] != state["revision"]:
            raise RuntimeError("Reserved release source does not match the checkpoint")

    def checkpoint(self, path, state):
        public = {k: v for k, v in state.items() if k not in ("directory", "worktree", "local_iphone")}
        asset = Path(path).parent / STATE_ASSET
        snapshot = json.dumps(public, sort_keys=True)
        version = state["version"]
        if self.published_checkpoints.get(version) == snapshot:
            return
        write_json(asset, public)
        run(["gh", "release", "upload", "v" + version, str(asset),
             "--repo", self.repository, "--clobber"])
        self.published_checkpoints[version] = snapshot

    def assets(self, version):
        return json.loads(run(["gh", "release", "view", "v" + version, "--repo", self.repository,
                               "--json", "assets"]))["assets"]

    def download(self, version, name, path):
        run(["gh", "release", "download", "v" + version, "--repo", self.repository,
             "--pattern", name, "--output", str(path), "--clobber"])


def make_api(config_path):
    adapter = module(ROOT / "Scripts/release-ios.py", "release_ios_api")
    config = json.loads(config_path.read_text())
    if config.get("team_id", adapter.TEAM) != adapter.TEAM:
        raise ValueError("Configured Apple signing team differs from this app")
    api = adapter.AppleAPI(config)
    return api, api.app()


def allocate(baseline, history, api, app_id, requested=None):
    versions = [baseline["version"], *(r["tagName"] for r in history)]
    versions.extend(v["attributes"]["versionString"]
                    for v in api.list("apps/" + app_id + "/appStoreVersions"))
    version = ".".join(map(str, version_tuple(requested))) if requested else next_version(versions)
    if version_tuple(version) <= max(map(version_tuple, versions)):
        raise ValueError("Release version must be greater than every reserved and Store version")
    builds = [int(b["attributes"]["version"]) for b in api.list("builds", **{"filter[app]": app_id})
              if b["attributes"]["version"].isdigit()]
    builds += [int(c.get("build", "0")) for c in baseline["channels"].values()]
    builds.append(int(baseline.get("build", "0")))
    return version, str(max(builds, default=0) + 1)


def preflight(channels, signing):
    if "homebrew" in channels:
        environment = dict(os.environ, NEOANKI_SIGNING_DIR=str(signing.resolve()))
        run(["python3", str(ROOT / "Scripts/sign-macos-app.py"), "--check"], env=environment)
    required = ["Apple-Distribution.cert.pem", "Apple-Distribution.key.pem", "AppleWWDRCAG3.cer"]
    if "mac" in channels:
        required += ["Mac-Installer-Distribution.cert.pem", "Mac-Installer-Distribution.key.pem"]
    for name in required:
        if not (signing / name).is_file():
            raise ValueError("Missing saved signing input: " + name)
    if {"ios", "mac"} & set(channels):
        adapter = module(ROOT / "Scripts/deploy-iphone.py", "release_distribution_preflight")
        with tempfile.TemporaryDirectory(prefix="neoanki-release-signing-preflight-") as directory:
            signer = adapter.Workflow(Path(directory))
            with signer.signing_keychain(signing, phase="preflight"):
                if "mac" in channels:
                    # Mac App Store installer certificates have a distinct EKU
                    # from security's generic pkgSign policy. Verify the CA
                    # chain here; productbuild/pkgutil still enforce purpose.
                    adapter.keychain_support.verify_chain(signer.run,
                        signing / "Mac-Installer-Distribution.cert.pem", policy="basic")


class Release:
    def __init__(self, github, api, app_id, state, directory, config, signing):
        self.github, self.api, self.app_id = github, api, app_id
        self.state, self.directory = state, Path(directory)
        self.config, self.signing = config, signing
        self.path = self.directory / "release.json"
        self.lock = threading.RLock()
        self.signing_preflighted = False
        self.source = self.directory / "source"
        if not self.source.exists():
            run(["git", "worktree", "add", "--detach", str(self.source), state["revision"]])
        if run(["git", "rev-parse", "HEAD"], cwd=self.source) != state["revision"]:
            raise RuntimeError("Release worktree source changed")
        self.verify_source()
        self.state["directory"], self.state["worktree"] = str(self.directory), str(self.source)

    def verify_source(self):
        if tree(self.source) != tree(self.source, self.state["revision"]):
            raise RuntimeError("Pinned release worktree contains source changes")

    def save(self, remote=False):
        with self.lock:
            write_json(self.path, self.state)
            if remote:
                self.github.checkpoint(self.path, self.state)

    def validate(self):
        if self.state.get("validation_failure"):
            raise RuntimeError("This candidate failed verification; fix the cause and abandon it before releasing new source")
        if "validation" in self.state:
            for item in self.state["validation"]:
                if sha(self.directory / item["log"]) != item["sha256"]:
                    raise RuntimeError("Validation evidence changed")
            return
        ci = self.state.get("validation_ci")
        if ci is None and self.state["tests"] and not self.state.get("validation_progress"):
            receipt = self.github.unit_validation(self.state["revision"])
            if receipt:
                log = self.directory / "local-validation.json"
                write_json(log, receipt)
                ci = {"log": log.name, "sha256": sha(log), "kind": "local_validation"}
                self.state["validation_ci"] = ci
                self.save()
                print("Reusing the exact-tree pre-push validation of " + receipt["url"], flush=True)
        if ci and sha(self.directory / ci["log"]) != ci["sha256"]:
            raise RuntimeError("Validation evidence changed")
        commands = []
        if ci is None:
            for prefix, names in self.state["tests"].items():
                cmd = ["swift", "test", "--parallel", "--filter", "|".join(names)]
                if not prefix:
                    cmd += ["--skip", "AppLaunchSmokeTests"]
                commands.append((prefix, cmd))
        if any(p.startswith("Sources/NeoAnkiAPI/") for p in self.state["changed_paths"]):
            commands.append(("", ["swift", "run", "neoanki-api-reference", "check"]))
        evidence = list(self.state.get("validation_progress", []))
        evidence.extend([None] * (len(commands) - len(evidence)))
        work = {}
        for index, (package, command) in enumerate(commands):
            saved = evidence[index]
            if saved is None:
                work.setdefault(package, []).append((index, command))
            elif saved["command"] != command or sha(self.directory / saved["log"]) != saved["sha256"]:
                raise RuntimeError("Validation evidence changed")

        def verify_package(package, checks):
            for index, command in checks:
                log = self.directory / f"verify-{index}.log"
                print("Verifying " + " ".join(command), flush=True)
                try:
                    run(command, cwd=self.source / package, log=log, env=environment)
                except Exception:
                    with self.lock:
                        if "validation_failure" not in self.state:
                            self.state["validation_failure"] = {"command": command, "log": log.name,
                                "sha256": sha(log) if log.exists() else None}
                            self.save(remote=True)
                    raise
                with self.lock:
                    evidence[index] = {"command": command, "package": package, "log": log.name, "sha256": sha(log)}
                    self.state["validation_progress"] = evidence
                    self.save()

        # The packages have separate SwiftPM build directories. Preserve
        # command order within each package and checkpoint by original index.
        if work:
            environment = os.environ.copy()
            environment["SDKROOT"] = run(["xcrun", "--sdk", "macosx", "--show-sdk-path"])
            with concurrent.futures.ThreadPoolExecutor(max_workers=len(work)) as pool:
                checks = [pool.submit(verify_package, package, commands) for package, commands in work.items()]
                for check in concurrent.futures.as_completed(checks):
                    check.result()
        self.state["validation"] = ([ci] if ci else []) + evidence
        self.save()

    def builder(self, channel):
        filename = "release-ios.py" if channel == "ios" else "release-macos-app-store.py"
        adapter = module(self.source / "Scripts" / filename, "release_builder_" + channel)
        owner = self

        class Builder(adapter.Workflow):
            def prepare(self):
                # The controller already ran the dependency-selected checks once.
                self.archive()

            def save(self):
                super().save()
                upload = self.state.get("phases", {}).get("upload")
                if upload and upload.get("status") == "attempting":
                    with owner.lock:
                        receipt = owner.state["phases"][channel]
                        if receipt.get("status") != "uploading":
                            receipt.update(status="uploading", package_sha256=next(
                                value for key, value in upload.items() if key.endswith("_sha256")))
                            # Durable cross-machine marker before sending to Apple.
                            owner.save(remote=True)

        args = SimpleNamespace(stage="upload", output=self.directory / channel,
            version=self.state["version"], build=self.state["build"], config=self.config,
            signing_dir=self.signing, reuse_build_from=None, allow_physical_test_waivers=False,
            rejection_evidence=self.source / ".build/rejection.json")
        return Builder(args)

    def build(self, channel):
        receipt = self.state["phases"][channel]
        if receipt.get("status") in ("uploading", "uploaded", "submitted", "available", "published"):
            return
        if channel == "homebrew":
            folder = self.directory / "homebrew"
            dmg = folder / ("NeoAnki2-" + self.state["version"] + "-mac-universal.dmg")
            if receipt.get("artifact_sha256") and dmg.exists() and sha(dmg) == receipt["artifact_sha256"]:
                return
            if receipt.get("artifact_sha256"):
                names = {a["name"] for a in self.github.assets(self.state["version"])}
                if dmg.name in names:
                    folder.mkdir(parents=True, exist_ok=True)
                    required = [dmg.name, dmg.name + ".sha256", "notarization.json"]
                    if not set(required) <= names:
                        raise RuntimeError("Partial Homebrew assets require the original signing Mac's receipt")
                    for name in required:
                        self.github.download(self.state["version"], name, folder / name)
                    if sha(dmg) != receipt["artifact_sha256"]:
                        raise RuntimeError("Published DMG differs from the reserved artifact")
                    return
            environment = os.environ.copy()
            environment.update(NEOANKI_RELEASE_VERSION=self.state["version"],
                               NEOANKI_RELEASE_BUILD_NUMBER=self.state["build"],
                               NEOANKI_SIGNING_DIR=str(self.signing))
            environment["NEOANKI_RELEASE_SIGNING_PREFLIGHTED"] = "1" if self.signing_preflighted else "0"
            # Developer ID signing and App Store exports both touch the user's
            # Keychain search list. Serialize those short-lived signing contexts.
            with (WORK / "signing.lock").open("w") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                run([str(self.source / "Scripts/build-release-artifact.sh"), str(folder)],
                    cwd=self.source, log=self.directory / "homebrew-build.log", env=environment)
            expected = dmg.with_suffix(dmg.suffix + ".sha256").read_text().split()[0]
            if sha(dmg) != expected:
                raise RuntimeError("Homebrew artifact checksum mismatch")
            receipt.update(status="built", artifact_sha256=expected, artifact=dmg.name)
        else:
            self.builder(channel).archive()
            receipt["status"] = "built"
        self.save()

    def export(self, channel):
        receipt = self.state["phases"][channel]
        if channel == "homebrew" or receipt.get("status") in ("uploading", "uploaded", "submitted", "available"):
            return
        with (WORK / "signing.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.builder(channel).export()

    def publish_store(self, channel):
        receipt = self.state["phases"][channel]
        if receipt.get("status") not in ("uploading", "uploaded", "submitted", "available"):
            builder = self.builder(channel)
            builder.upload()
            receipt["status"] = "uploaded"
            self.save(remote=True)
        if receipt.get("status") not in ("submitted", "available"):
            publisher = AppStorePublisher(self.api, self.app_id, "IOS" if channel == "ios" else "MAC_OS",
                self.state["version"], self.state["build"], receipt, lambda: self.save(remote=True),
                listing(self.source, "IOS" if channel == "ios" else "MAC_OS"), self.state["notes"])
            publisher.submit()
        with self.lock:
            self.state["channels"][channel] = {
                "version": self.state["version"], "build": self.state["build"],
                "revision": self.state["revision"], "inputs": self.state["inputs"][channel],
                "build_id": receipt["build_id"], "status": receipt["status"],
            }
            self.save(remote=True)

    def publish_homebrew(self):
        receipt = self.state["phases"]["homebrew"]
        if receipt.get("status") == "published":
            return
        tag = "v" + self.state["version"]
        dmg = self.directory / "homebrew" / receipt["artifact"]
        if sha(dmg) != receipt["artifact_sha256"]:
            raise RuntimeError("Homebrew artifact changed after validation")
        cask = ('cask "neoanki2" do\n  version "' + self.state["version"] + '"\n  sha256 "' +
                receipt["artifact_sha256"] + '"\n\n  url "https://github.com/' + self.github.repository +
                '/releases/download/v#{version}/NeoAnki2-#{version}-mac-universal.dmg"\n'
                '  name "NeoAnki2"\n  desc "Native, local-first spaced-repetition app with FSRS scheduling"\n'
                '  homepage "https://neoanki2.github.io/"\n  depends_on macos: :sonoma\n'
                '  app "NeoAnki2.app"\nend\n')
        prior = json.loads(run(["gh", "api", "repos/" + TAP + "/contents/Casks/neoanki2.rb?ref=main"]))
        prior_content = base64.b64decode(prior["content"]).decode()
        import re
        current_version = re.search(r'\bversion\s+"([^"]+)"', prior_content)
        if not current_version or version_tuple(current_version[1]) > version_tuple(self.state["version"]):
            raise RuntimeError("Official tap is newer or has an unknown version; refusing to downgrade")
        # Only the progress checkpoint is mutable. Existing signed artifacts
        # must retain their original bytes, including on a partial-publication resume.
        assets = {a["name"] for a in self.github.assets(self.state["version"])}
        files = [dmg, Path(str(dmg) + ".sha256"), dmg.parent / "notarization.json"]
        missing = []
        for artifact in files:
            if artifact.name in assets:
                observed = self.directory / ("published-" + artifact.name)
                self.github.download(self.state["version"], artifact.name, observed)
                if sha(observed) != sha(artifact):
                    raise RuntimeError("Published asset bytes changed: " + artifact.name)
            else:
                missing.append(str(artifact))
        if missing:
            run(["gh", "release", "upload", tag, *missing, "--repo", self.github.repository])
        run(["gh", "release", "edit", tag, "--repo", self.github.repository, "--draft=false", "--latest"])
        if prior_content != cask:
            payload = self.directory / "tap-update.json"
            write_json(payload, {"message": "Update NeoAnki2 to " + self.state["version"],
                                "branch": "main", "sha": prior["sha"],
                                "content": base64.b64encode(cask.encode()).decode()})
            run(["gh", "api", "--method", "PUT", "repos/" + TAP + "/contents/Casks/neoanki2.rb",
                 "--input", str(payload)])
        with self.lock:
            receipt["status"] = "published"
            self.state["channels"]["homebrew"] = {
                "version": self.state["version"], "build": self.state["build"],
                "revision": self.state["revision"], "inputs": self.state["inputs"]["mac"], "status": "published",
            }
            self.save(remote=True)

    def publish(self):
        self.github.verify_release_source(self.state)
        self.verify_source()
        history = self.github.history()
        if history and version_tuple(history[0]["tagName"]) > version_tuple(self.state["version"]):
            raise RuntimeError("A newer release was reserved; refusing to publish an older candidate")
        errors, pending = {}, {}
        # A receipt can be final before its channel baseline is saved. Keep
        # reconciling those receipts, but leave already reconciled channels alone.
        outstanding = [
            channel for channel in self.state["selected"]
            if self.state["phases"][channel].get("status") not in ("published", "submitted", "available")
            or self.state["channels"].get(channel, {}).get("version") != self.state["version"]
        ]
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            futures = {pool.submit(self.publish_homebrew if c == "homebrew" else self.publish_store,
                                   *([] if c == "homebrew" else [c])): c for c in outstanding}
            for future in concurrent.futures.as_completed(futures):
                channel = futures[future]
                try:
                    future.result()
                except Pending as error:
                    pending[channel] = str(error)
                except Exception as error:
                    errors[channel] = str(error)
        self.state["pending"], self.state["errors"] = pending, errors
        self.state["complete"] = not pending and not errors
        if self.state["complete"]:
            self.finish_publication()
        else:
            self.save(remote=True)
        return errors, pending

    def finish_publication(self):
        """Checkpoint completed publication and mark the GitHub release published.

        The local save comes first, so a failed upload leaves publication complete here but
        pending on GitHub; resuming a complete release calls this again to repair that.
        """
        self.save(remote=True)
        # iOS-only releases must not displace the latest Mac DMG download.
        run(["gh", "release", "edit", "v" + self.state["version"], "--repo", self.github.repository,
             "--draft=false", "--latest=" + ("true" if "homebrew" in self.state["selected"] else "false")])

    def publish_until_ready(self, wait_seconds):
        # Apple processing usually takes minutes but can take hours. Each check
        # reads GitHub and App Store Connect, so poll at a modest interval.
        deadline = time.monotonic() + wait_seconds
        errors, waiting = self.publish()
        if waiting and not errors:
            print("Waiting for Apple processing/cancellation; completed channels are retained.", flush=True)
        while waiting and not errors and time.monotonic() < deadline:
            time.sleep(min(PUBLICATION_POLL_SECONDS, max(0, deadline - time.monotonic())))
            errors, waiting = self.publish()
        return errors, waiting


def iphone_identity(state):
    """The iOS version/build this release delivers to the phone."""
    if "ios" in state.get("selected", ()):
        return {"version": state["version"], "build": state["build"]}
    ios = state["channels"]["ios"]
    return {"version": ios["version"], "build": ios["build"]}


def prepare_release_iphone(release):
    """Sign the phone update while the Store exports and uploads run.

    Needs no phone. Best effort: on failure no receipt is recorded, so
    install_release_iphone prepares a fresh attempt after publication.
    """
    state = release.state
    local = state.setdefault("local_iphone", {"status": "planned"})
    if local.get("receipt") or local.get("status", "planned") != "planned":
        return
    identity = {**iphone_identity(state), "sourceRevision": state["revision"]}
    attempt = int(local.get("attempt", 0)) + 1
    try:
        output = release.directory / f"iphone-{attempt}"
        path = output / "deployment.json"
        release.verify_source()
        if output.exists():
            raise RuntimeError(str(output) + " already exists; leaving it for post-publication recovery")
        local.update(status="preparing", attempt=attempt, **identity)
        release.save()
        command = [str(ROOT / "Scripts/deploy-iphone.sh"), "--source-dir", str(release.source),
                   "--output", str(output), "--version", identity["version"], "--build", identity["build"],
                   "--signing-dir", str(release.signing), "--prepare-only"]
        archived = release.directory / "ios/NeoAnki2.xcarchive/Products/Applications/NeoAnki2.app"
        if "ios" in state["selected"] and archived.is_dir():
            # The phone runs the exact binary submitted to Apple, without a fourth build.
            command += ["--app", str(archived)]
        # Store exports have finished; keep Keychain search-list edits serialized anyway.
        with (WORK / "signing.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            run(command, log=release.directory / f"iphone-{attempt}-prepare.log")
        receipt = json.loads(path.read_text())
        if receipt.get("phase") != "prepared" or any(receipt.get(k) != v for k, v in identity.items()):
            raise RuntimeError("Prepared iPhone update differs from the release identity")
    except Exception as error:
        local.update(status="planned", prepare_error=str(error))
        release.save()
        print("IPHONE_DEPLOY_PREPARE_DEFERRED=" + str(error), flush=True)
        return
    local.update(status="prepared", receipt=str(path))
    local.pop("prepare_error", None)
    release.save()
    print("IPHONE_DEPLOY_STATUS=prepared", flush=True)


def deliver_release_iphone(release, device=None):
    """Prepare the signed phone update, then install it at once.

    Runs while Apple processes the Store uploads, so the phone does not wait for
    publication. Returns the installation error, or None. When preparation is
    deferred, the installation runs after publication instead.
    """
    prepare_release_iphone(release)
    if release.state.get("local_iphone", {}).get("status", "planned") == "planned":
        return None
    try:
        install_release_iphone(release, device)
    except Exception as error:
        return str(error)
    return None


def install_release_iphone(release, device=None):
    """Finish local delivery independently of the Store channels' progress."""
    state = release.state
    identity = {**iphone_identity(state), "sourceRevision": state["revision"]}
    local = state.setdefault("local_iphone", {"status": "planned"})
    device = device or local.get("requested_device")
    if device:
        local["requested_device"] = device

    def verified(path):
        receipt = json.loads(path.read_text())
        if any(receipt.get(k) != v for k, v in identity.items()):
            raise RuntimeError("iPhone deployment receipt differs from the released source/version")
        if receipt.get("installed") is True and (receipt.get("installedVersionVerified") is True or receipt.get("launched") is True):
            if device and device not in (receipt.get("device"), receipt.get("deviceIdentifier"), receipt.get("deviceUDID")):
                raise RuntimeError("iPhone receipt belongs to another device; inspect the saved deployment")
            local.update(status="installed", installation_verified=True,
                         installed_and_launched=receipt.get("launched", False), **identity, receipt=str(path))
            local.pop("error", None)
            release.save()
            print("IPHONE_DEPLOY_STATUS=installed", flush=True)
            print("IPHONE_DEPLOY_DEVICE=" + receipt["device"], flush=True)
            print("IPHONE_DEPLOY_RECEIPT=" + str(path), flush=True)
            return True
        return False

    try:
        resume = None
        if local.get("receipt"):
            path = Path(local["receipt"])
            if path.exists() and verified(path):
                return
            if local.get("installation_verified") or local.get("installed_and_launched") or local.get("status") == "installed":
                raise RuntimeError("Verified iPhone receipt is missing; refusing an automatic reinstall")
            if path.exists():
                resume = path.parent
        release.verify_source()
        # For Mac-only releases the planner established identical iOS inputs;
        # keep the last released iOS version/build while using pinned source.
        attempt = int(local.get("attempt", 0)) + (0 if resume else 1)
        output = resume or release.directory / f"iphone-{attempt}"
        path = output / "deployment.json"
        local.update(status="attempting", attempt=attempt, receipt=str(path), **identity)
        local.pop("error", None)
        release.save()
        command = [str(ROOT / "Scripts/deploy-iphone.sh"), "--source-dir", str(release.source),
                   "--resume" if resume else "--output", str(output), "--version", identity["version"],
                   "--build", identity["build"],
                   "--signing-dir", str(release.signing)]
        if device:
            command += ["--device", device]
        invocation = int(local.get("invocation", 0)) + 1
        local["invocation"] = invocation
        release.save()
        log = release.directory / f"iphone-{attempt}-delivery-{invocation}.log"
        # Show the ready-to-connect signal immediately, after build/signing.
        run(command, log=log, live=True)
        if not path.exists() or not verified(path):
            raise RuntimeError("iPhone deployment did not verify the installed version; see " + str(log))
    except Exception as error:
        local.update(status="blocked", error=str(error))
        release.save()
        raise


def upgrade_local_mac(release, app=MAC_APP):
    """Upgrade this Mac's Homebrew install to the published release and launch it once.

    Runs after Homebrew publication, while Apple processes the Store uploads.
    A NeoAnki2 that does not quit on request is never killed: the step stops
    so the library is not interrupted mid-write.
    """
    state = release.state
    local = state.setdefault("local_mac", {"status": "planned"})
    if (local.get("status") == "upgraded" or "homebrew" not in state["selected"]
            or state["phases"]["homebrew"].get("status") != "published"):
        return
    if run(["brew", "list", "--cask", "--versions", "neoanki2"], check=False).returncode:
        local.update(status="not_installed")
        release.save()
        print("MAC_UPGRADE_STATUS=not_installed", flush=True)
        return
    version, build = state["version"], state["build"]
    log = release.directory / "mac-upgrade.log"

    def installed():
        try:
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        except OSError:
            return None
        return info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")

    try:
        if installed() != (version, build):
            run(["brew", "update", "--quiet"], log=log)
            if run(["pgrep", "-x", "NeoAnki2"], check=False).returncode == 0:
                run(["pkill", "-TERM", "-x", "NeoAnki2"], check=False)
                deadline = time.monotonic() + 60
                while run(["pgrep", "-x", "NeoAnki2"], check=False).returncode == 0:
                    if time.monotonic() > deadline:
                        raise RuntimeError("NeoAnki2 did not quit; quit it and resume the release")
                    time.sleep(1)
            with log.open("ab") as stream:
                upgrade = subprocess.run(["brew", "upgrade", "--cask", CASK], stdout=stream, stderr=subprocess.STDOUT)
            if upgrade.returncode:
                raise RuntimeError("brew upgrade failed; see " + str(log))
        if installed() != (version, build):
            raise RuntimeError(f"{app} is not {version} ({build}) after the Homebrew upgrade")
        run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)],
            log=release.directory / "mac-signature.log")
        gatekeeper = release.directory / "mac-gatekeeper.log"
        run(["spctl", "--assess", "-vv", str(app)], log=gatekeeper)
        if "source=Notarized Developer ID" not in gatekeeper.read_text():
            raise RuntimeError("Gatekeeper does not accept the upgraded app as notarized; see " + str(gatekeeper))
        receipt = {"version": version, "build": build, "sourceRevision": state["revision"],
                   "appPath": str(app), "installedAt": now(), "signatureVerified": True,
                   "notarizationAccepted": True}
        if not local.get("launched"):
            run(["open", "-a", str(app)])
            receipt.update(launchRequestedAt=now(), launchedAfterUpgrade=True, launchCountAfterUpgrade=1)
        path = release.directory / "mac-upgrade.json"
        write_json(path, receipt)
        local.update(status="upgraded", version=version, build=build, launched=True, receipt=str(path))
        local.pop("error", None)
        release.save()
        print("MAC_UPGRADE_STATUS=upgraded", flush=True)
    except Exception as error:
        local.update(status="blocked", error=str(error))
        release.save()
        raise


def local_mac(release, errors):
    """Upgrade this Mac after Homebrew publication; a failure is reported, not fatal to the Store channels."""
    try:
        upgrade_local_mac(release)
    except Exception as error:
        errors["mac"] = str(error)


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def locally_finished(state):
    """Both local installs are verified (or the Mac had nothing to upgrade)."""
    mac = state.get("local_mac", {}).get("status")
    return (state.get("local_iphone", {}).get("status") == "installed"
            and ("homebrew" not in state["selected"] or mac in ("upgraded", "not_installed")))


def finish_release(release):
    """Clean disposable outputs once publication and both local installs are done."""
    state = release.state
    if not state.get("complete") or not locally_finished(state) or state.get("cleanup", {}).get("status") == "complete":
        return
    try:
        result = clean_release(release.directory, state, run=run, installed_mac_app=MAC_APP,
                               github_assets=lambda version: release.github.assets(version))
    except Exception as error:
        state["cleanup"] = {"status": "blocked", "error": str(error)}
        release.save()
        print("RELEASE_CLEANUP_ERROR=" + str(error), flush=True)
        return
    state["cleanup"] = {"status": "complete", "reclaimed_bytes": result.get("reclaimed_bytes")}
    release.save()
    print("RELEASE_CLEANUP=complete reclaimed_bytes=" + str(result.get("reclaimed_bytes")), flush=True)


def start_background_submission(release, args):
    """Continue Apple processing, Store submission, and cleanup after this command returns.

    The detached run waits for the release lock this process holds, so it
    starts once the foreground command exits.
    """
    log = release.directory / "submission.log"
    command = [sys.executable, str(ROOT / "Scripts/release.py"), "--resume", release.state["version"],
               "--background-submission", "--config", str(args.config), "--signing-dir", str(args.signing_dir)]
    with log.open("ab") as stream:
        subprocess.Popen(command, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
                         start_new_session=True)
    print("RELEASE_APPLE_SUBMISSION=background", flush=True)
    print("RELEASE_SUBMISSION_LOG=" + str(log), flush=True)


def status(state, api, app_id):
    result = {"version": state["version"], "revision": state.get("revision"), "channels": {}}
    for key in ("local_iphone", "local_mac", "cleanup"):
        if key in state:
            result[key] = state[key]
    for channel, released in state["channels"].items():
        receipt = state.get("phases", {}).get(channel, {})
        version = state["version"] if channel in state.get("selected", []) else released["version"]
        if channel == "homebrew":
            tap = json.loads(run(["gh", "api", "repos/" + TAP + "/contents/Casks/neoanki2.rb?ref=main"]))
            import re
            actual = re.search(r'\bversion\s+"([^"]+)"', base64.b64decode(tap["content"]).decode())
            result["channels"][channel] = {"version": actual[1] if actual else None,
                                           "state": receipt.get("status", released.get("status", "published"))}
        else:
            platform = "IOS" if channel == "ios" else "MAC_OS"
            versions = api.list("apps/" + app_id + "/appStoreVersions", **{
                "filter[platform]": platform, "filter[versionString]": version,
            })
            result["channels"][channel] = {"version": version,
                "state": [version_state(v) for v in versions] or ["NOT_YET_VISIBLE"]}
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--plan", action="store_true", help="read-only affected-channel/version preview")
    parser.add_argument("--offline", action="store_true", help="use migration baseline for an offline --plan")
    mode.add_argument("--resume", metavar="VERSION", help="resume the exact saved release, not a new version")
    mode.add_argument("--abandon", metavar="VERSION", help="stop a saved release without deleting its history or published channels")
    mode.add_argument("--status", action="store_true", help="read-only latest release/Apple state")
    parser.add_argument("--version", help="optional explicit shared version, greater than all existing versions")
    parser.add_argument("--notes", default="Bug fixes and reliability improvements.", help="App Store What's New and release notes")
    parser.add_argument("--wait-seconds", type=int, default=0,
                        help="seconds to wait for Apple processing before a detached run takes over "
                             "submission (default 0; the detached run waits up to six hours)")
    parser.add_argument("--background-submission", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--config", type=Path, default=SIGNING / "app-store-connect.json")
    parser.add_argument("--signing-dir", type=Path, default=SIGNING)
    parser.add_argument("--device", help="target iPhone name, CoreDevice identifier, or UDID for local installation")
    parser.add_argument("--defer-iphone", action="store_true",
                        help="publish now and leave paired iPhone preparation and installation for an explicit resume")
    args = parser.parse_args(argv)
    args.config = args.config.expanduser().resolve()
    args.signing_dir = args.signing_dir.expanduser().resolve()
    if args.wait_seconds < 0:
        parser.error("--wait-seconds must be nonnegative")
    for name in ("resume", "abandon"):
        if getattr(args, name):
            setattr(args, name, ".".join(map(str, version_tuple(getattr(args, name)))))
    if args.offline and not args.plan:
        parser.error("--offline is only available with --plan")
    if args.defer_iphone and args.device:
        parser.error("--defer-iphone cannot be combined with --device")
    if args.background_submission and not args.resume:
        parser.error("--background-submission requires --resume")
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / "release.lock").open("w") as lock:
        try:
            # The detached submitter queues behind the command that started it.
            fcntl.flock(lock, fcntl.LOCK_EX | (0 if args.background_submission else fcntl.LOCK_NB))
        except BlockingIOError:
            active = WORK / "active.json"
            version = json.loads(active.read_text())["version"] if active.exists() else "VERSION"
            raise RuntimeError("Another release command is running, usually the background Apple submission; "
                               "it ends after Apple processing. See " + str(WORK / version / "submission.log")) from None
        github = None if args.offline else GitHub()
        baseline, history = (json.loads((ROOT / ".release/baseline.json").read_text()), []) if args.offline else github.baseline()
        if args.status:
            api, app_id = make_api(args.config)
            local_path = WORK / baseline["version"] / "release.json"
            latest = dict(baseline)
            if local_path.exists():
                saved = json.loads(local_path.read_text())
                if saved.get("revision") == baseline.get("revision"):
                    latest.update({k: saved[k] for k in ("local_iphone", "local_mac", "cleanup") if k in saved})
            print(json.dumps(status(latest, api, app_id), indent=2))
            return 0
        if args.abandon:
            path = WORK / args.abandon / "release.json"
            state = json.loads(path.read_text()) if path.exists() else copy.deepcopy(baseline)
            if state["version"] != args.abandon or "selected" not in state:
                raise ValueError("No checkpoint exists for that version")
            state.update(complete=True, abandoned=True)
            write_json(path, state)
            if state.get("reserved"):
                github.checkpoint(path, state)
            print("Stopped release " + args.abandon + "; published channels and evidence retained.")
            return 0
        # Explicit recovery uses the pinned worktree even if today's manifest
        # is temporarily invalid or the developer is working on another change.
        proposal = None if args.resume else plan(ROOT, baseline, AppInputs.load(ROOT))
        active_path = WORK / "active.json"
        local = None
        if active_path.exists():
            pointer = json.loads(active_path.read_text())
            path = WORK / pointer["version"] / "release.json"
            if path.exists():
                candidate = json.loads(path.read_text())
                local_iphone = candidate.get("local_iphone", {})
                phone_pending = local_iphone.get("status", "installed") != "installed" and not local_iphone.get("deferred")
                if not candidate.get("abandoned") and (not candidate.get("complete") or phone_pending):
                    local = candidate
        pending_state = local or (baseline if baseline.get("complete") is False else None)
        if local and version_tuple(local["version"]) < version_tuple(baseline["version"]):
            raise ValueError("Remote release advanced beyond the pending local release; inspect its checkpoint")
        if args.plan:
            if pending_state:
                print(json.dumps({"resume": pending_state["version"], "channels": pending_state["selected"],
                                  "phases": pending_state["phases"]}, indent=2))
                return 0
            if not args.offline and proposal["channels"]:
                api, app_id = make_api(args.config)
                proposal["version"], proposal["build"] = allocate(baseline, history, api, app_id, args.version)
            print(json.dumps({k: v for k, v in proposal.items() if k != "inputs"}, indent=2))
            return 0
        # The detached submitter publishes pinned source; the checkout may have moved on.
        main_revision = None if args.background_submission else github.main_source()
        if not args.resume and not proposal["channels"] and not pending_state:
            print("No application changes; nothing to release.")
            return 0
        api, app_id = make_api(args.config)
        resume = args.resume or (pending_state["version"] if pending_state else None)
        if resume:
            version_tuple(resume)
            path = WORK / resume / "release.json"
            state = json.loads(path.read_text()) if path.exists() else copy.deepcopy(baseline)
            if state["version"] != resume or "selected" not in state:
                raise ValueError("No checkpoint exists for requested release")
            if version_tuple(state["version"]) < version_tuple(baseline["version"]):
                raise ValueError("A newer release exists; refusing to resume an older version")
            if state.get("app_id", app_id) != app_id:
                raise ValueError("Saved release belongs to a different Apple app")
            if not args.resume and any(proposal["inputs"][p] != state["inputs"][p] for p in ("ios", "mac")):
                raise ValueError("App sources changed during a pending release; finish it with --resume " + resume)
        else:
            version, build = allocate(baseline, history, api, app_id, args.version)
            checked_channels = set(proposal["channels"])
            preflight(proposal["channels"], args.signing_dir)
            revision = main_revision
            if tree(ROOT) != tree(ROOT, revision):
                raise ValueError("Working tree changed since main verification; release not reserved")
            proposal = plan(ROOT, baseline, AppInputs.load(ROOT))
            if set(proposal["channels"]) - checked_channels:
                preflight(proposal["channels"], args.signing_dir)
            state = dict(schema_version=1, version=version, build=build, revision=revision,
                         repository=github.repository, branch="main", source_origin="main", notes=args.notes,
                         selected=proposal["channels"], inputs=proposal["inputs"], tests=proposal["tests"],
                         changed_paths=proposal["changed_paths"], channels=copy.deepcopy(baseline["channels"]),
                         app_id=app_id, phases={c: {"status": "planned"} for c in proposal["channels"]}, complete=False,
                         local_iphone={"status": "planned"})
            write_json(WORK / version / "release.json", state)
        github.verify_release_source(state)
        write_json(active_path, {"version": state["version"]})
        if not state.get("reserved"):
            github.reserve(state)
            state["reserved"] = True
            write_json(WORK / state["version"] / "release.json", state)
            github.checkpoint(WORK / state["version"] / "release.json", state)
        release = Release(github, api, app_id, state, WORK / state["version"], args.config.resolve(), args.signing_dir.resolve())
        release.signing_preflighted = resume is None
        if args.background_submission:
            errors, waiting = release.publish_until_ready(PUBLICATION_WAIT_SECONDS)
            finish_release(release)
            print(json.dumps({"version": state["version"], "pending": waiting, "errors": errors,
                              "complete": state.get("complete", False)}, indent=2), flush=True)
            if waiting or errors:
                print("Resume with ./Scripts/release.sh --resume " + state["version"])
            return 1 if errors or waiting else 0
        local_iphone = state.setdefault("local_iphone", {"status": "planned"})
        if args.defer_iphone and local_iphone["status"] != "installed":
            local_iphone["deferred"] = True
            release.save()
        elif args.resume and not args.defer_iphone and local_iphone.pop("deferred", False):
            release.save()
        defer_iphone = args.defer_iphone or local_iphone.get("deferred", False)
        print("Release " + state["version"] + ": " + ", ".join(state["selected"]), flush=True)
        errors, waiting = {}, {}
        phone_attempted = False
        if not state.get("complete"):
            release.validate()
            # Build unsigned Store archives and the notarized DMG concurrently;
            # serialize Keychain exports, then publish independent channels together.
            with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                list(pool.map(release.build, state["selected"]))
            # Sign and install the phone update from the iOS archive while the
            # Store exports, uploads, and Apple processing run.
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
                delivering = None if defer_iphone else pool.submit(deliver_release_iphone, release, args.device)
                for channel in state["selected"]:
                    release.export(channel)
                release.save(remote=True)
                errors, waiting = release.publish_until_ready(args.wait_seconds)
                local_mac(release, errors)
                phone_error = delivering.result() if delivering else None
            # A failed early installation is reported once; resume retries it.
            phone_attempted = not defer_iphone and state.get("local_iphone", {}).get("status", "planned") != "planned"
            if phone_error:
                errors["iphone"] = phone_error
        else:
            release.finish_publication()
            local_mac(release, errors)
        if state.get("complete") and not defer_iphone and not phone_attempted:
            try:
                install_release_iphone(release, args.device)
            except Exception as error:
                errors["iphone"] = str(error)
        finish_release(release)
        print(json.dumps(status(state, api, app_id), indent=2))
        print("RELEASE_RECEIPT=" + str(release.path))
        for channel, message in {**waiting, **errors}.items():
            print(channel + ": " + message)
        if local_iphone.get("deferred"):
            print("IPHONE_DEPLOY_STATUS=deferred")
        store_errors = {c for c in errors if c in state["selected"]}
        if waiting and not store_errors:
            # Uploads are done; Apple processing alone remains. Submission and
            # cleanup finish detached so this command need not wait for Apple.
            start_background_submission(release, args)
        if store_errors or {"iphone", "mac"} & errors.keys() or local_iphone.get("deferred"):
            # A running background submission holds the lock; resume after it finishes.
            print("Resume with ./Scripts/release.sh --resume " + state["version"])
        return 1 if errors else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print("RELEASE_ERROR=" + str(error), file=sys.stderr)
        sys.exit(1)
