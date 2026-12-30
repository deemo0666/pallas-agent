"""llama.cpp's server as LlamaServer.framework, for the model that runs on the phone (本机模型,
App/LocalModel.swift). The app loads it only when that model is used.

Apart from build.py and in a folder of its own (Embedded/llama/Build), so that neither a new engine makes it
again nor a change here asks every checkout for a new engine. embed.sh puts it into the app and checks, with
engine_inputs.py, that it was made from the sources at hand.

    python3 Embedded/llama.py        (Python 3.12, cmake and ninja: `pip install cmake ninja`)
"""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tarfile
import tempfile

from downloads import fetch, run
from engine_inputs import LLAMA, inputs, record

SRC = Path(__file__).resolve().parent
BUILD = SRC / "llama/Build"
TAG = "b12977"
DIGEST = "1c4ba891dd2411e1f09cf1b3c914439a272a0aaffd13f7314a1e1aea1b1e2f8d"


def server(temp, stage):
    archive = fetch(f"llama.cpp-{TAG}.tar.gz", f"https://github.com/ggml-org/llama.cpp/archive/refs/tags/{TAG}.tar.gz", DIGEST)
    with tarfile.open(archive) as tar:
        tar.extractall(temp, filter="data")
    source, build = temp / f"llama.cpp-{TAG}", temp / "llama-build"
    options = dict(CMAKE_BUILD_TYPE="Release", CMAKE_SYSTEM_NAME="iOS", CMAKE_OSX_SYSROOT="iphoneos",
                   CMAKE_OSX_ARCHITECTURES="arm64", CMAKE_OSX_DEPLOYMENT_TARGET="18.0", CMAKE_MACOSX_BUNDLE="OFF",
                   BUILD_SHARED_LIBS="OFF", GGML_METAL="ON", GGML_METAL_EMBED_LIBRARY="ON", GGML_NATIVE="OFF",
                   GGML_OPENMP="OFF", GGML_CCACHE="OFF", LLAMA_BUILD_TESTS="OFF", LLAMA_BUILD_EXAMPLES="OFF",
                   LLAMA_BUILD_TOOLS="ON", LLAMA_BUILD_SERVER="ON", LLAMA_BUILD_APP="OFF", LLAMA_BUILD_UI="OFF",
                   LLAMA_USE_PREBUILT_UI="OFF", LLAMA_CONNECT="OFF", LLAMA_OPENSSL="OFF", LLAMA_SUBPROCESS="OFF",
                   LLAMA_CURL="OFF", LLAMA_BUILD_HTML="OFF")
    run("cmake", "-S", source, "-B", build, "-G", "Ninja", *(f"-D{k}={v}" for k, v in options.items()))
    run("cmake", "--build", build, "--target", "llama-server-impl")
    framework = stage / "Frameworks/LlamaServer.framework"
    framework.mkdir(parents=True)
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    clang = ["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios18.0", "-isysroot", sdk]
    shim, binary = temp / "pallas_llama.o", framework / "LlamaServer"
    run(*clang, "-std=c++17", "-O2", "-fvisibility=hidden", *(f"-I{source / d}" for d in ["common", "include", "ggml/include"]),
        "-c", SRC / "llama/pallas_llama.cpp", "-o", shim)
    run(*clang, "-dynamiclib", "-install_name", "@rpath/LlamaServer.framework/LlamaServer", "-Wl,-dead_strip",
        "-Wl,-exported_symbol,_pallas_llama_serve", "-Wl,-exported_symbol,_pallas_llama_stop",
        shim, *sorted(build.rglob("*.a")), "-framework", "Foundation", "-framework", "Metal", "-framework", "Accelerate",
        "-o", binary)
    (framework / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="io.dshlocal.LlamaServer",
        CFBundleExecutable="LlamaServer", CFBundleName="LlamaServer", CFBundlePackageType="FMWK",
        CFBundleShortVersionString=TAG.removeprefix("b"), CFBundleVersion="1", MinimumOSVersion="18.0")))
    # The names go into the symbols for crash logs, then out of what ships.
    (stage / "dSYMs").mkdir()
    run("xcrun", "dsymutil", binary, "-o", stage / "dSYMs/LlamaServer.framework.dSYM")
    run("xcrun", "strip", "-x", binary)


if __name__ == "__main__":
    sources = inputs(LLAMA)
    with tempfile.TemporaryDirectory(prefix="pallas-llama-") as folder:
        temp = Path(folder)
        stage = temp / "stage"
        stage.mkdir()
        server(temp, stage)
        record(LLAMA, stage, sources)
        shutil.rmtree(BUILD, ignore_errors=True)
        shutil.copytree(stage, BUILD, symlinks=True)
    print(f"Made {BUILD.relative_to(SRC.parent)}")
