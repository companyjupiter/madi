"""Build and stage Madi's Windows x64 engines. Requires Python 3 and the Zig in .zigversion."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
from urllib.request import urlopen
import zipfile

ROOT = Path(__file__).resolve().parents[1]
STAGE = ROOT / "out" / "desktop-native" / "windows"
WHEEL = "https://files.pythonhosted.org/packages/31/0a/f354fb7176b81747d870f7991dc763e157a934c717b67b58456bc63da3df/numpy-2.2.6-cp311-cp311-win_amd64.whl"
WHEEL_HASH = "e8213002e427c69c45a52bbd94163084025f533a55a59d6f9c5b820774ef3303"
ASSETS = ("WHISPER_BPE.bin", "mel_filters.bin", "suppress_tokens.bin",
          "resnet34_diar.bin", "kaldi_melbank.bin", "silero_vad.bin", "pyannote_osd.bin")
# madi-engine.exe does everything and needs AVX2. madi-cpu.exe decodes audio
# files, and transcribes them on processors without AVX2.
RUNTIME = ("madi-engine.exe", "translate-engine.exe", "madi-cpu.exe", "madi-openblas.dll", "OpenBLAS-LICENSE.txt")


def download(url, digest, cache):
    path = cache / digest
    if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
        return path
    with urlopen(url, timeout=120) as reply:
        data = reply.read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"SHA-256 mismatch for {url}")
    with tempfile.NamedTemporaryFile(dir=cache, delete=False) as file:
        file.write(data)
    os.replace(file.name, path)
    return path


def stage_assets(target, cache):
    reference = json.loads((ROOT / "design/parity/runtime-assets-reference.json").read_text(encoding="utf-8"))
    hashes = {row["name"]: row["sha256"] for row in reference["files"]}
    release = (ROOT / "apps/macos/scripts/madi_release.sh").read_text(encoding="utf-8")
    assets_dir = ROOT / "engine/metal/assets"
    for name in ASSETS:
        source = assets_dir / name
        if source.is_file():
            data = source.read_bytes()
        else:
            url = re.search(r'^DEFAULT_ASSETS_URL="([^"]+)"', release, re.M)[1]
            sha = re.search(r'^DEFAULT_ASSETS_SHA256="([0-9a-f]+)"', release, re.M)[1]
            with tarfile.open(download(url, sha, cache)) as archive:
                member, = (m for m in archive if m.isfile() and Path(m.name).name == name)
                data = archive.extractfile(member).read()
        if hashlib.sha256(data).hexdigest() != hashes[name]:
            raise ValueError(f"Invalid runtime asset: {name}")
        (target / name).write_bytes(data)


def prepare(zig, target):
    required = (ROOT / ".zigversion").read_text(encoding="utf-8").strip()
    if subprocess.check_output([zig, "version"], text=True).strip() != required:
        raise ValueError(f"The Whisper engine requires Zig {required}")
    cache = ROOT / "out/desktop-native/download-cache"
    cache.mkdir(parents=True, exist_ok=True)
    (target / "assets").mkdir(parents=True, exist_ok=True)
    stage_assets(target / "assets", cache)
    with zipfile.ZipFile(download(WHEEL, WHEEL_HASH, cache)) as wheel:
        lib, = (n for n in wheel.namelist() if n.startswith("numpy.libs/libscipy_openblas") and n.endswith(".dll"))
        license_file, = (n for n in wheel.namelist() if n.endswith(".dist-info/LICENSE.txt"))
        (target / "madi-openblas.dll").write_bytes(wheel.read(lib))
        (target / "OpenBLAS-LICENSE.txt").write_bytes(wheel.read(license_file))
    with tempfile.TemporaryDirectory() as temp:
        build = Path(temp)
        executable = build / "madi-cpu.exe"
        shader = (ROOT / "engine/cpu/linear.hlsl").read_text(encoding="utf-8")
        (build / "linear_shader.inc").write_text(
            'static constexpr char shader_source[] = R"HLSL(' + shader + ')HLSL";\n', encoding="utf-8")
        objects = []
        for source in ("whisper_cpu", "windows_graphics"):
            obj = str(build / (source + ".o"))
            subprocess.run([zig, "c++", "-target", "x86_64-windows-gnu", "-std=c++17", "-O3",
                            "-I", temp, "-c", f"engine/cpu/{source}.cpp", "-o", obj], cwd=ROOT, check=True)
            objects.append(obj)
        subprocess.run([zig, "build-exe", "-target", "x86_64-windows-gnu", "-O", "fast", "-fstrip",
                        "-lc++", "-lc", "-ld3d11", "-ldxgi", *objects, "--dep", "whisper",
                        "-Mroot=engine/cpu/transcribe.zig", "-Mwhisper=engine/metal/transcribe.zig",
                        "-femit-bin="+str(executable)], cwd=ROOT, check=True)
        shutil.copyfile(executable, target / executable.name)
        modern = ["-target", "x86_64-windows-gnu", "-mcpu", "x86_64_v3", "-O", "fast", "-fstrip", "-lc"]
        (build / "options.zig").write_text("pub const graphics_test = false;\n", encoding="utf-8")
        engine = build / "madi-engine.exe"
        subprocess.run([zig, "build-exe", *modern, "engine/cpu/device_d3d11.c", "-ld3d11", "-ldxgi",
                        "--dep", "whisper", "--dep", "options", "-Mroot=engine/cpu/engine.zig",
                        "-Mwhisper=engine/metal/transcribe.zig", "-Moptions=" + str(build / "options.zig"),
                        "-femit-bin=" + str(engine)], cwd=ROOT, check=True)
        shutil.copyfile(engine, target / engine.name)
    # Shipped as a binary, like the Mac's translation engines.
    prebuilt = ROOT / "engine/prebuilt/windows"
    digest, name = (prebuilt / "SHA256SUMS").read_text(encoding="utf-8").split()
    if hashlib.sha256((prebuilt / name).read_bytes()).hexdigest() != digest:
        raise ValueError(f"{name} does not match engine/prebuilt/windows/SHA256SUMS")
    shutil.copyfile(prebuilt / name, target / name)


def package(host, runtime, dest):
    entries = [(host, "Madi.exe")]
    # A build with the GNU target loads WebView2 through this DLL; MSVC links it in.
    loader = host.with_name("WebView2Loader.dll")
    if loader.is_file():
        entries.append((loader, loader.name))
    entries.extend((runtime / name, name) for name in RUNTIME)
    entries.extend((runtime / "assets" / name, "assets/"+name) for name in ASSETS)
    entries.extend((ROOT / name, name) for name in ("LICENSE", "NOTICE", "THIRD_PARTY_LICENSES.md"))
    entries.append((ROOT / "engine/prebuilt/LICENSE.md", "TRANSLATE_ENGINE_LICENSE.md"))
    entries.extend((f, "licenses/"+f.name) for f in (ROOT/"apps/desktop/licenses").iterdir() if f.is_file())
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as tmp:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as bundle:
            for path, name in entries:
                bundle.write(path, name)
    os.replace(tmp.name, dest)


def make_installer(bundle, output, makensis):
    # The installer embeds the same files as the portable distribution.
    # Microsoft replaces the file behind this link now and then. Check the new
    # one's Microsoft signature before changing the hash.
    cache = ROOT / "out/desktop-native/download-cache"
    cache.mkdir(parents=True, exist_ok=True)
    webview = download("https://go.microsoft.com/fwlink/p/?LinkId=2124703",
                       "63e5bf691a7ef836950a28ab98dca63a0572bdadabe15a69588e61cf7f1812a1", cache)
    output.parent.mkdir(parents=True, exist_ok=True)
    define = "/D" if os.name == "nt" else "-D"
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        payload = work / "payload"
        with zipfile.ZipFile(bundle) as archive:
            archive.extractall(payload)
        removals = []
        for path in sorted(payload.rglob("*"), reverse=True):
            action = "RMDir" if path.is_dir() else "Delete"
            name = path.relative_to(payload).as_posix().replace("/", "\\")
            removals.append(f'{action} "$INSTDIR\\{name}"')
        manifest = work / "remove.nsh"
        manifest.write_text("\n".join(removals), encoding="utf-8")
        dest = work / "Setup.exe"
        values = {"OUTPUT": dest, "ICON": ROOT / "apps/desktop/src-tauri/icons/icon.ico",
                  "PAYLOAD": payload, "BOOTSTRAPPER": webview, "REMOVE_FILES": manifest,
                  "VERSION": (ROOT / "VERSION").read_text(encoding="utf-8").strip()}
        subprocess.run([makensis, *(define + key + "=" + str(path) for key, path in values.items()),
                        str(ROOT / "apps/desktop/windows/installer.nsi")], check=True)
        shutil.copyfile(dest, output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default=os.environ.get("ZIG", "zig"))
    parser.add_argument("--stage", type=Path, default=STAGE)
    parser.add_argument("--package-host", type=Path, help="Package an already-built Tauri host and staged runtime")
    parser.add_argument("--zip", type=Path, default=ROOT/"out/Madi-Windows-x64.zip")
    parser.add_argument("--installer", type=Path, help="Also create a per-user Windows setup EXE")
    parser.add_argument("--makensis", default="makensis")
    args = parser.parse_args()
    if args.installer and not args.package_host:
        parser.error("--installer requires --package-host")
    if args.package_host:
        # Stale bytecode would make every user's PC compile the shaders for minutes.
        subprocess.run([args.zig, "test", "engine/cpu/shaders.zig"], cwd=ROOT, check=True)
        package(args.package_host, args.stage.resolve(), args.zip)
        if args.installer:
            make_installer(args.zip, args.installer, args.makensis)
    else:
        prepare(args.zig, args.stage.resolve())
