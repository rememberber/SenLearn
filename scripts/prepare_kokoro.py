#!/usr/bin/env python3
"""Fetch pinned build-time assets. SenLearn never downloads models at runtime."""
import argparse
import contextlib
import os
import time
import uuid
import concurrent.futures
import hashlib
import json
from pathlib import Path
import shutil
import tarfile
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent.parent
LOCK = ROOT / 'Models/kokoro.lock.json'

def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''): digest.update(chunk)
    return digest.hexdigest()

def contained(root, member):
    target = (root / member).resolve()
    if root.resolve() not in target.parents and target != root.resolve():
        raise ValueError(f'Archive path escapes destination: {member}')

MAX_EXTRACT_BYTES = 700 * 1024 * 1024
MAX_ENTRIES = 30_000

def validate_members(entries):
    total = 0
    seen = set()
    for name, size in entries:
        key = str(Path(name)).casefold()
        if key in seen or size < 0 or "\\" in name:
            raise ValueError(f"Duplicate or malformed archive path: {name}")
        seen.add(key)
        total += size
        if len(seen) > MAX_ENTRIES or total > MAX_EXTRACT_BYTES:
            raise ValueError("Archive exceeds extraction limits")

def unpack(archive, destination):
    if archive.suffix == '.zip':
        with zipfile.ZipFile(archive) as bundle:
            validate_members((m.filename, m.file_size) for m in bundle.infolist())
            for member in bundle.infolist():
                contained(destination, member.filename)
                if (member.external_attr >> 16) & 0o170000 == 0o120000:
                    raise ValueError('Unexpected symbolic link in runtime archive')
            bundle.extractall(destination)
    else:
        with tarfile.open(archive) as bundle:
            validate_members((m.name, m.size) for m in bundle.getmembers())
            for member in bundle.getmembers():
                contained(destination, member.name)
                if not (member.isfile() or member.isdir()):
                    raise ValueError(f'Unexpected non-regular archive entry: {member.name}')
            bundle.extractall(destination)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache-directory', type=Path, help='Optional retained verified downloads; default is temporary')
    parser.add_argument('--offline', action='store_true', help='Only install from verified cache, never download')
    args = parser.parse_args()
    lock = json.loads(LOCK.read_text())
    with contextlib.ExitStack() as stack:
        cache = args.cache_directory or Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='SenLearn-download-')))
        cache.mkdir(parents=True, exist_ok=True)
        install(lock,cache,args.offline)

def install(lock,cache,offline=False):
    def fetch(asset):
        archive = cache / asset['archive']
        if not archive.exists() or archive.stat().st_size != asset['size'] or sha256(archive) != asset['sha256']:
            if offline: raise ValueError(f'Verified cache missing: {archive.name}')
            temporary = archive.with_name(archive.name + '.' + uuid.uuid4().hex + '.partial')
            print(f"Downloading {asset['name']}…", flush=True)
            try:
                with urllib.request.urlopen(asset['url'], timeout=60) as response, temporary.open('xb') as output:
                    size = 0
                    start = time.monotonic()
                    while True:
                        if time.monotonic() - start > 1800: raise TimeoutError('Download deadline exceeded')
                        chunk = response.read(1024 * 1024)
                        if not chunk: break
                        size += len(chunk)
                        if size > asset['size']: raise ValueError('Asset exceeds locked size')
                        output.write(chunk)
                    if size != asset['size']: raise ValueError('Asset size mismatch')
                if sha256(temporary) != asset['sha256']: raise ValueError(f"Checksum mismatch: {asset['name']}")
                temporary.replace(archive)
            finally:
                temporary.unlink(missing_ok=True)
        print(f"Verified {asset['name']}", flush=True)
        return asset, archive
    # No installed asset is touched until every download has passed its checksum.
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        archives = list(pool.map(fetch, lock['assets']))
    with tempfile.TemporaryDirectory(prefix='SenLearn-Kokoro-') as workspace:
        temporary_root = Path(workspace)
        replacements = []
        for asset, archive in archives:
            extract = temporary_root / asset['name']; extract.mkdir()
            unpack(archive, extract)
            source = extract / asset['extractedPath']
            destination = ROOT / asset['destination']
            if not source.is_dir(): raise ValueError(f"Missing extracted resource: {source}")
            replacements.append((source, destination))
        # Model bundle keeps all upstream license files; the unused GPL runtime data
        # is excluded from the installed resource tree. The original archive remains verified.
        model_source = replacements[0][0]
        if (model_source / "espeak-ng-data").exists():
            shutil.rmtree(model_source / "espeak-ng-data")
        for name in lock["requiredFiles"]:
            if not (model_source / name).is_file(): raise ValueError(f"Missing model file: {name}")
        (model_source / "SenLearn-model.json").write_text(json.dumps({
            "name": lock["model"], "archiveSHA256": lock["assets"][0]["sha256"],
            "voices": lock["voices"], "runtime": lock["runtime"]
        }, ensure_ascii=False, indent=2) + "\n")

        # Prepare every independent incoming directory before changing an installed tree.
        # On failure, retain all prior assets until a complete replacement is ready.
        staged = []
        installed = []
        try:
            for source, destination in replacements:
                destination.parent.mkdir(parents=True, exist_ok=True)
                if destination.is_symlink(): raise ValueError(f"Linked destination: {destination}")
                token = uuid.uuid4().hex
                incoming = destination.with_name(destination.name + ".incoming-" + token)
                previous = destination.with_name(destination.name + ".previous-" + token)
                staged.append((incoming, destination, previous))
                shutil.copytree(source, incoming)
            for incoming, destination, previous in staged:
                had_previous = destination.exists()
                if had_previous: destination.rename(previous)
                try:
                    incoming.rename(destination)
                except BaseException:
                    if had_previous: previous.rename(destination)
                    raise
                installed.append((destination, previous, had_previous))
        except BaseException:
            for destination, previous, had_previous in reversed(installed):
                shutil.rmtree(destination)
                if had_previous: previous.rename(destination)
            raise
        else:
            for _, previous, had_previous in installed:
                if had_previous: shutil.rmtree(previous)
        finally:
            for incoming, _, _ in staged:
                if incoming.exists(): shutil.rmtree(incoming)
    print('Kokoro resources ready. Open SenLearn.xcodeproj and run; no runtime download is needed.')

if __name__ == '__main__': main()
