"""Which sources each part of Embedded/Build was made from, file by file.

Embedded/Build is not in git: it outlives branch switches and goes along when the tree is copied. An old one
once went into apps for two weeks without three engine patches, and nothing said so. Making a part records the
sources it was made from in Embedded/Build, and embed.sh runs this file to compare them with the sources at
hand: `engine_inputs.py BUILD [PART]` prints what is wrong and exits 1, or prints nothing.

Patching or copying files into Embedded/Build by hand is how that engine came to miss patches, so there is no
command that records a part as current without building it. Runs under the system Python (3.9) that Xcode's
build phase finds.
"""
import hashlib
import os
from pathlib import Path
import re
import sys
from typing import NamedTuple

ROOT = Path(__file__).resolve().parent
# What building or testing in place leaves behind.
SKIP = {"target", "node_modules", "__pycache__", ".DS_Store"}


class Part(NamedTuple):
    named: str  # In a message, before "made from".
    record: str  # Under Embedded/Build.
    sources: list  # Under Embedded; a folder counts with everything in it.


# engine/ is not here: embed.sh copies it fresh into every app.
ENGINE = Part("the engine in Embedded/Build was", "engine-inputs.sha256", [
    "build.py", "downloads.py", "prune.py", "tcti_fix.py", "bundle_host_deps.mjs", "package.json", "package-lock.json",
    "guest/bundler/package.json", "guest/bundler/package-lock.json", "session-deletion/core.mjs", "patches/*.diff", "native"])
# The server of the model on the phone (llama.py), in Embedded/llama/Build. Not downloads.py: the archive it fetches has its digest in llama.py.
LLAMA = Part("the on-device model's server in Embedded/llama/Build was", "llama-inputs.sha256", ["llama.py", "llama/pallas_llama.cpp"])


def inputs(part, root=ROOT):
    """The sources as they are now: path under Embedded → SHA-256."""
    paths = {path for name in part.sources for path in root.glob(name)}
    for path in list(paths):
        for folder, folders, names in os.walk(path):
            folders[:] = [name for name in folders if name not in SKIP]
            paths.update(Path(folder, name) for name in names if name not in SKIP)
    return {path.relative_to(root).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(paths) if path.is_file()}


def record(part, build, sources):
    """Written as `shasum -a 256` does."""
    (build / part.record).write_text("".join(f"{digest}  {name}\n" for name, digest in sorted(sources.items())))


def recorded(part, build):
    lines = (build / part.record).read_text().splitlines()
    return {name: digest for digest, name in (line.split("  ", 1) for line in lines)}


def native_remade(root=ROOT):
    """tests/guest-speed/dshsystem.sh compiled native/ again and nothing else: the other sources stay as recorded."""
    build = root / "Build"
    if (build / ENGINE.record).is_file():
        others = {name: digest for name, digest in recorded(ENGINE, build).items() if not name.startswith("native/")}
        native = {name: digest for name, digest in inputs(ENGINE, root).items() if name.startswith("native/")}
        record(ENGINE, build, {**others, **native})


def problem(part, build, root=ROOT):
    """Why this part of `build` must not go into an app, or None."""
    if not (build / part.record).is_file():
        return f"Nothing records which sources {part.named} made from ({part.record} is missing)."
    made, now = recorded(part, build), inputs(part, root)
    # The patches embed.sh names, it adds to the app's copy of an engine made before them. Once an engine has
    # one, embed.sh leaves it alone, so a newer version of that patch does need a new engine.
    late = {f"patches/{name}" for name in re.findall(r"[\w-]+\.diff", (root / "embed.sh").read_text())}
    differ = sorted(name for name in {**made, **now}
                    if made.get(name) != now.get(name) and not (name in late and name not in made))
    if differ:
        names = ", ".join(f"Embedded/{name}" for name in differ[:3])
        more = f" and {len(differ) - 3} more" if len(differ) > 3 else ""
        return f"{part.named[0].upper()}{part.named[1:]} not made from these sources (differ: {names}{more})."


if __name__ == "__main__":
    part = LLAMA if sys.argv[2:] == ["llama"] else ENGINE
    found = problem(part, Path(sys.argv[1]))
    if found:
        print(found)
        sys.exit(1)
