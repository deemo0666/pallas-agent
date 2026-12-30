"""Pinned downloads, kept in a cache, and locked npm packages, for everything build.py makes."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess

src = Path(__file__).resolve().parent
cache = Path(os.environ.get("DSH_LOCAL_CACHE", Path.home() / "Library/Caches/dsh-local-runtime")).resolve()
cache.mkdir(parents=True, exist_ok=True)

def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)

def fetch(name, url, digest):
    path = cache / name
    if not path.exists():
        part = path.with_suffix(".partial")
        run("curl", "-fLsS", "--retry", "2", url, "-o", part)
        part.replace(path)
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise ValueError(f"Checksum mismatch for {name}")
    return path

def dependencies(folder, lock):
    folder.mkdir()
    for name in ["package.json", "package-lock.json"]:
        shutil.copy(lock / name, folder)
    run("npm", "ci", "--ignore-scripts", "--os=linux", "--cpu=arm64", "--libc=glibc",
        "--no-fund", "--no-audit", cwd=folder)
    return folder / "node_modules"
