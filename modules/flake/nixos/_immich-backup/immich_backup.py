"""Back up immich's media to Proton Drive, and check the copy there.

Wired up by modules/flake/nixos/immich-backup.nix, which sets the environment
read below and runs it as the immich user:

  immich-backup backup   upload what is new since the last run
  immich-backup verify   download a random sample and compare it, and the
                         listing of its folders, with the manifest

The manifest (state dir, and a copy on Proton next to the media) records every
uploaded file: path, size, mtime, sha256, sha1. A file is uploaded when its
size or mtime differs from the manifest and its content hash does too. New
files are hard-linked into a staging tree inside the media dataset (the CLI
refuses symlinks), and that tree is uploaded in one call with folder merge,
so only new files cost API calls.

Nothing is ever deleted on Proton: a file deleted in immich stays in the
backup, and a changed file becomes a new revision there.
"""

import fcntl
import hashlib
import json
import os
import random
import shutil
import stat
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

ENV = os.environ
MEDIA = Path(ENV["IMMICH_BACKUP_MEDIA"])
INCLUDE = ENV["IMMICH_BACKUP_INCLUDE"].split()
REMOTE = ENV["IMMICH_BACKUP_REMOTE"].rstrip("/")
STATE = Path(ENV["IMMICH_BACKUP_STATE"])
PROTON = ENV.get("PROTON_DRIVE", "proton-drive")
SAMPLE_BYTES = int(ENV.get("IMMICH_BACKUP_SAMPLE_BYTES", 5 * 2**30))
SAMPLE_FILES = int(ENV.get("IMMICH_BACKUP_SAMPLE_FILES", 300))
LIST_DIRS = int(ENV.get("IMMICH_BACKUP_LIST_DIRS", 50))
MAX_AGE_HOURS = float(ENV.get("IMMICH_BACKUP_MAX_AGE_HOURS", 50))

STAGING = MEDIA / ".proton-staging"
MANIFEST = STATE / "manifest.json"
LAST_SUCCESS = STATE / "last-success"
# immich rewrites these mount-check markers on every start: nothing to keep.
SKIP_NAMES = {".immich"}
DOWNLOAD_BATCH = 50


class Failure(Exception):
    pass


def log(msg):
    print(msg, flush=True)


def gib(n):
    return f"{n / 2**30:.2f} GiB"


# --- Proton Drive CLI -------------------------------------------------------


def proton(group, command, *args):
    """Run one CLI command with --json; returns (returncode, stdout, stderr)."""
    cmd = [PROTON, group, command, "--json", *args]
    r = subprocess.run(cmd, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    return r.returncode, r.stdout, r.stderr


def tail(text, lines=5):
    return "\n".join(text.strip().splitlines()[-lines:])


def transfer_summary(stdout):
    """The JSON object upload/download print last (counters and failures)."""
    for line in reversed(stdout.splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                return json.loads(line)
            except json.JSONDecodeError:
                continue
    return None


def describe_failures(summary, stderr):
    if summary and summary.get("failures"):
        shown = [f"{f['name']}: {f['error']}" for f in summary["failures"][:10]]
        more = len(summary["failures"]) - len(shown)
        return "\n".join(shown + ([f"... and {more} more"] if more > 0 else []))
    return tail(stderr) or "no output"


def ensure_remote_root():
    rc, _, _ = proton("filesystem", "info", REMOTE)
    if rc == 0:
        return
    parent, name = REMOTE.rsplit("/", 1)
    rc, _, err = proton("filesystem", "create-folder", parent, name)
    if rc != 0:
        raise Failure(f"cannot create {REMOTE} on Proton Drive (signed in?):\n{tail(err)}")


def upload(local_paths, file_strategy):
    return proton(
        "filesystem",
        "upload",
        "--file-conflict-strategy",
        file_strategy,
        "--folder-conflict-strategy",
        "merge",
        "--skip-thumbnails",
        *map(str, local_paths),
        REMOTE,
    )


# --- local state ------------------------------------------------------------


def digests(path):
    sha256, sha1 = hashlib.sha256(), hashlib.sha1()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            sha256.update(chunk)
            sha1.update(chunk)
    return sha256.hexdigest(), sha1.hexdigest()


def load_manifest():
    if MANIFEST.exists():
        return json.loads(MANIFEST.read_text())
    return {"version": 1, "files": {}}


def save_manifest(manifest):
    tmp = MANIFEST.with_suffix(".tmp")
    tmp.write_text(json.dumps(manifest, indent=0, sort_keys=True))
    os.replace(tmp, MANIFEST)


def scan():
    """(relative path, stat) of every regular file in the included folders."""
    for top in INCLUDE:
        base = MEDIA / top
        if not base.is_dir():
            continue
        for root, dirs, files in os.walk(base):
            dirs.sort()
            for name in sorted(files):
                if name in SKIP_NAMES:
                    continue
                path = Path(root) / name
                st = path.lstat()
                if stat.S_ISREG(st.st_mode):
                    yield path.relative_to(MEDIA).as_posix(), st


def count_tree(root):
    """Files and folders under root, as the CLI's transfer summary counts them."""
    n = 0
    for _, dirs, files in os.walk(root):
        n += len(dirs) + len(files)
    return n


# --- backup -----------------------------------------------------------------


def backup():
    if not os.path.ismount(MEDIA):
        raise Failure(f"{MEDIA} is not mounted (USB drive unplugged, or pool not imported)")

    manifest = load_manifest()
    files = manifest["files"]
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")

    shutil.rmtree(STAGING, ignore_errors=True)
    STAGING.mkdir(mode=0o700)
    try:
        staged, touched, seen = {}, 0, 0
        for rel, st in scan():
            seen += 1
            old = files.get(rel)
            if old and old["size"] == st.st_size and old["mtime_ns"] == st.st_mtime_ns:
                continue
            sha256, sha1 = digests(MEDIA / rel)
            entry = {
                "size": st.st_size,
                "mtime_ns": st.st_mtime_ns,
                "sha256": sha256,
                "sha1": sha1,
                "uploaded": now,
            }
            if old and old["sha256"] == sha256:
                # Only the mtime changed: Proton already has this content.
                old["mtime_ns"] = st.st_mtime_ns
                touched += 1
                continue
            dst = STAGING / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            os.link(MEDIA / rel, dst)
            staged[rel] = entry

        if not staged:
            if touched:
                save_manifest(manifest)
            LAST_SUCCESS.write_text(now + "\n")
            return f"Nothing new to upload ({seen} files already backed up)."

        size = sum(e["size"] for e in staged.values())
        log(f"Uploading {len(staged)} new or changed files ({gib(size)}) ...")
        ensure_remote_root()
        expected = count_tree(STAGING)
        started = time.monotonic()
        rc, out, err = upload(sorted(STAGING.iterdir()), "create-new-revision")
        summary = transfer_summary(out)
        if rc != 0 or summary is None or summary.get("failedItems"):
            raise Failure(
                f"upload of {len(staged)} files failed; they are retried next run:\n"
                + describe_failures(summary, err)
            )
        done = summary["transferredItems"] + summary["skippedItems"]
        if done != expected:
            raise Failure(f"upload accounted for {done} of {expected} files and folders")

        files.update(staged)
        save_manifest(manifest)
        upload_manifest()
        LAST_SUCCESS.write_text(now + "\n")
        minutes = (time.monotonic() - started) / 60
        return (
            f"Uploaded {len(staged)} files ({gib(size)}) in {minutes:.0f} min; "
            f"{len(files)} files in the backup."
        )
    finally:
        shutil.rmtree(STAGING, ignore_errors=True)


def upload_manifest():
    """A copy on Proton, so a restore can be checked without this machine."""
    folder = STATE / "manifest-upload"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    shutil.copyfile(MANIFEST, folder / "manifest.json")
    rc, out, err = upload([folder / "manifest.json"], "create-new-revision")
    shutil.rmtree(folder, ignore_errors=True)
    if rc != 0:
        raise Failure("media uploaded, but the manifest copy failed:\n" + describe_failures(transfer_summary(out), err))


# --- verify -----------------------------------------------------------------


def pick_sample(files):
    """Random files up to SAMPLE_BYTES / SAMPLE_FILES, plus the newest DB dump."""
    rels = list(files)
    random.shuffle(rels)
    dumps = [r for r in rels if r.startswith("backups/")]
    if dumps:
        newest = max(dumps, key=lambda r: files[r]["mtime_ns"])
        rels.remove(newest)
        rels.insert(0, newest)
    chosen, total = [], 0
    for rel in rels:
        if len(chosen) >= SAMPLE_FILES or total >= SAMPLE_BYTES:
            break
        chosen.append(rel)
        total += files[rel]["size"]
    return chosen, total


def parent(rel):
    return rel.rsplit("/", 1)[0] if "/" in rel else ""


def check_downloads(files, sample, workdir, problems):
    groups = defaultdict(list)
    for rel in sample:
        groups[parent(rel)].append(rel)
    checked = 0
    for i, (folder, rels) in enumerate(sorted(groups.items())):
        for j in range(0, len(rels), DOWNLOAD_BATCH):
            batch = rels[j:j + DOWNLOAD_BATCH]
            out_dir = workdir / f"{i}-{j}"
            out_dir.mkdir()
            rc, out, err = proton("filesystem", "download", *[f"{REMOTE}/{r}" for r in batch], str(out_dir))
            if rc != 0:
                summary = transfer_summary(out)
                problems.append(f"download from {folder or '/'} failed:\n{describe_failures(summary, err)}")
            for rel in batch:
                local = out_dir / rel.rsplit("/", 1)[-1]
                if not local.exists():
                    problems.append(f"missing on Proton (or not downloaded): {rel}")
                    continue
                sha256, _ = digests(local)
                if sha256 != files[rel]["sha256"]:
                    problems.append(f"content differs from the manifest: {rel}")
                else:
                    checked += 1
                local.unlink()
    return checked, groups


def check_listings(files, folders, problems):
    children = defaultdict(dict)
    for rel, entry in files.items():
        children[parent(rel)][rel.rsplit("/", 1)[-1]] = entry
    listed = 0
    for folder in folders[:LIST_DIRS]:
        rc, out, err = proton("filesystem", "list", f"{REMOTE}/{folder}")
        try:
            nodes = json.loads(out) if rc == 0 else None
        except json.JSONDecodeError:
            nodes = None
        if nodes is None:
            problems.append(f"cannot list {folder}:\n{tail(err)}")
            continue
        remote = {}
        for node in nodes:
            if node.get("type") == "file" and node.get("name", {}).get("ok"):
                rev = node.get("activeRevision") or {}
                remote[node["name"]["value"]] = (
                    rev.get("claimedSize"),
                    (rev.get("claimedDigests") or {}).get("sha1"),
                )
        for name, entry in children[folder].items():
            listed += 1
            if name not in remote:
                problems.append(f"missing on Proton: {folder}/{name}")
                continue
            size, sha1 = remote[name]
            if size is not None and size != entry["size"]:
                problems.append(f"size differs on Proton: {folder}/{name} ({size} != {entry['size']})")
            elif sha1 and sha1 != entry["sha1"]:
                problems.append(f"sha1 differs on Proton: {folder}/{name}")
    return listed, min(len(folders), LIST_DIRS)


def verify():
    problems = []
    if not LAST_SUCCESS.exists():
        problems.append("no successful backup recorded yet")
    else:
        age = (time.time() - LAST_SUCCESS.stat().st_mtime) / 3600
        if age > MAX_AGE_HOURS:
            problems.append(f"last successful backup was {age:.0f} hours ago")

    files = load_manifest()["files"]
    if not files:
        raise Failure("\n".join(problems + ["the manifest is empty: nothing to check"]))

    sample, size = pick_sample(files)
    log(f"Downloading a sample of {len(sample)} files ({gib(size)}) ...")
    workdir = STATE / "verify"
    shutil.rmtree(workdir, ignore_errors=True)
    workdir.mkdir(mode=0o700)
    try:
        checked, groups = check_downloads(files, sample, workdir, problems)
    finally:
        shutil.rmtree(workdir, ignore_errors=True)
    folders = list(groups)
    random.shuffle(folders)
    listed, n_folders = check_listings(files, folders, problems)

    if problems:
        shown = problems[:20] + ([f"... and {len(problems) - 20} more"] if len(problems) > 20 else [])
        raise Failure(f"{len(problems)} problem(s) with the backup on Proton Drive:\n" + "\n".join(shown))
    return (
        f"Backup OK: downloaded {checked} files ({gib(size)}) and all match their sha256; "
        f"{listed} files in {n_folders} folders listed as expected. "
        f"{len(files)} files in the backup."
    )


# --- main -------------------------------------------------------------------


def main():
    action = {"backup": backup, "verify": verify}.get(sys.argv[1] if len(sys.argv) > 1 else "")
    if action is None:
        sys.exit("usage: immich-backup backup|verify")
    report = STATE / f"report-{sys.argv[1]}"
    report.unlink(missing_ok=True)
    with open(STATE / "lock", "w") as lock:
        # backup and verify share the CLI's session and cache: one at a time.
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            message, code = action(), 0
        except Failure as e:
            message, code = str(e), 1
    log(message)
    report.write_text(message + "\n")
    sys.exit(code)


if __name__ == "__main__":
    main()
