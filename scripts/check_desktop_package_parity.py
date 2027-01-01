#!/usr/bin/env python3
"""Headless macOS package/runtime relocation check. Does not launch native UI."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out/desktop-package"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    args = parser.parse_args()
    bundle = args.bundle.resolve(strict=True)
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == "tv.devart.madi.parity"
    assert info["LSMinimumSystemVersion"] == "14.0"
    source_info = plistlib.loads((ROOT / "apps/desktop/src-tauri/Info.plist").read_bytes())
    capture_usage_keys = ["NSMicrophoneUsageDescription", "NSScreenCaptureUsageDescription", "NSAudioCaptureUsageDescription"]
    assert all(info[key] == source_info[key] for key in capture_usage_keys)
    executable_name = info["CFBundleExecutable"]
    original_helper = bundle / "Contents/MacOS/madi-audio-decode"
    signature = subprocess.run(["codesign", "--verify", "--deep", "--strict", str(bundle)], capture_output=True, text=True)
    if signature.returncode:
        raise SystemExit(signature.stderr)
    description = subprocess.run(["codesign", "-d", "--verbose=2", str(bundle)], capture_output=True, text=True, check=True)
    assert "Signature=adhoc" in description.stderr
    entitlements = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)], stderr=subprocess.DEVNULL))
    assert entitlements.get("com.apple.security.device.audio-input") is True
    assert not entitlements.get("com.apple.security.app-sandbox", False)
    libraries = subprocess.check_output(["otool", "-L", str(bundle / "Contents/MacOS" / executable_name)], text=True).splitlines()[1:]
    for line in libraries:
        assert not any(path in line for path in ("/Users/", "/Applications/", "/opt/homebrew/")), line
    runtime_assets = json.loads((ROOT / "design/parity/runtime-assets-reference.json").read_text())
    bundled_assets = bundle / "Contents/Resources/assets-small"
    for asset in runtime_assets["files"]:
        path = bundled_assets / asset["name"]
        assert path.stat().st_size == asset["bytes"] and digest(path) == asset["sha256"]
    for source, name in [(ROOT / "LICENSE", "LICENSE"), (ROOT / "NOTICE", "NOTICE"),
                         (ROOT / "THIRD_PARTY_LICENSES.md", "THIRD_PARTY_LICENSES.md"),
                         (ROOT / "engine/prebuilt/LICENSE.md", "TRANSLATE_ENGINE_LICENSE.md")]:
        assert digest(bundle / "Contents/Resources" / name) == digest(source)
    engines = {}
    direct_notices = {}
    for source in sorted((ROOT / "apps/desktop/licenses").iterdir()):
        assert source.is_file()
        path = bundle / "Contents/Resources/apps/desktop/licenses" / source.name
        assert digest(path) == digest(source)
        direct_notices[source.name] = digest(path)
    for name in ("transcribe", "translate-engine-2b", "translate-engine-4b"):
        path = bundle / "Contents/MacOS" / name
        subprocess.run(["codesign", "--verify", "--strict", str(path)], check=True, capture_output=True)
        assert subprocess.check_output(["lipo", "-archs", str(path)], text=True).strip() == "arm64"
        build_info = subprocess.check_output(["xcrun", "vtool", "-show-build", str(path)], text=True)
        assert any(line.split() == ["minos", "14.0"] for line in build_info.splitlines())
        engines[name] = dict(bytes=path.stat().st_size, sha256=digest(path))
    # No compiler, Cargo or repo-relative cwd is available to the invoked tools.
    environment = dict(os.environ, PATH="/usr/bin:/bin")
    with tempfile.TemporaryDirectory(prefix="madi-package-relocation-") as directory:
        root = Path(directory)
        relocated = root / bundle.name
        shutil.copytree(bundle, relocated, symlinks=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(relocated)], check=True, capture_output=True)
        executable = relocated / "Contents/MacOS" / executable_name
        helper = relocated / "Contents/MacOS/madi-audio-decode"
        resolved = Path(subprocess.check_output([str(executable), "--native-helper-path"], cwd=root, env=environment, text=True).strip())
        assert resolved == helper.resolve() and digest(helper) == digest(original_helper)
        layout = json.loads(subprocess.check_output([str(executable), "--runtime-layout"], cwd=root, env=environment))
        expected_layout = dict(decoder=helper, transcribe=helper.with_name("transcribe"),
                               translate2b=helper.with_name("translate-engine-2b"),
                               translate4b=helper.with_name("translate-engine-4b"),
                               assetsDirectory=relocated / "Contents/Resources/assets-small")
        assert layout == {key: str(path.resolve()) for key, path in expected_layout.items()}
        source = root / "공개 테스트 source.wav"
        with wave.open(str(source), "wb") as output:
            output.setnchannels(1)
            output.setsampwidth(2)
            output.setframerate(16000)
            output.writeframes(struct.pack("<h", 1000) * 16000)
        original_hash = digest(source)
        scratch = root / "owned decode"
        scratch.mkdir()
        reply = json.loads(subprocess.check_output([str(resolved), str(source), str(scratch)], cwd=root, env=environment))
        assert reply["status"] == "ok"
        wav = Path(reply["path"]).resolve(strict=True)
        assert wav.is_relative_to(scratch.resolve())
        with wave.open(str(wav), "rb") as output:
            assert (output.getnchannels(), output.getsampwidth(), output.getframerate(), output.getnframes()) == (1, 2, 16000, 16000)
            frames = output.readframes(16000)
            assert any(frames)
        capture = json.loads(subprocess.check_output([str(executable), "--native-capture-replay", str(source)], cwd=root, env=environment, timeout=45))
        assert capture == dict(sampleCount=16000, pcmSHA256=hashlib.sha256(frames).hexdigest(), stopped=True, devicesOpened=False,
                               segments=[dict(name="seg00000.wav", offsetBits="0000000000000000", hadSpeech=True,
                                              wavBytes=32044, wavSHA256=digest(wav))], ownedDirectoryCleaned=True)
        assert digest(source) == original_hash
        # Remove only the copied helper temporarily: installed resolution must
        # fail instead of using the original checkout's development helper.
        hidden = helper.with_name("decoder-hidden-for-check")
        helper.rename(hidden)
        missing = subprocess.run([str(executable), "--native-helper-path"], cwd=root, env=environment, capture_output=True)
        hidden.rename(helper)
        assert missing.returncode == 1 and not missing.stdout.strip() and b"os error 2" in missing.stderr
        # Each required executable and asset must be found in the copied bundle;
        # absent files or a symlink back to the original checkout cannot pass.
        # A bundle without the translation engines is allowed, a linked one is not.
        required = [helper, *[helper.with_name(name) for name in engines],
                    *[relocated / "Contents/Resources/assets-small" / asset["name"] for asset in runtime_assets["files"]]]
        for path in required:
            original = bundle / path.relative_to(relocated)
            hidden = path.with_name(path.name + ".package-check-hidden")
            path.rename(hidden)
            try:
                missing = subprocess.run([str(executable), "--runtime-layout"], cwd=root, env=environment, capture_output=True)
                if path.name.startswith("translate-engine-"):
                    key = "translate" + path.name[-2:]
                    assert missing.returncode == 0 and json.loads(missing.stdout) == dict(layout, **{key: None})
                else:
                    assert missing.returncode == 1 and not missing.stdout.strip()
                path.symlink_to(original)
                linked = subprocess.run([str(executable), "--runtime-layout"], cwd=root, env=environment, capture_output=True)
                assert linked.returncode == 1 and not linked.stdout.strip()
            finally:
                if path.is_symlink():
                    path.unlink()
                hidden.rename(path)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(relocated)], check=True, capture_output=True)
    OUT.mkdir(parents=True, exist_ok=True)
    archive = OUT / "Madi-UI-Dev.app.zip"
    subprocess.run(["ditto", "-c", "-k", "--keepParent", str(bundle), str(archive)], check=True)
    report = {
        "schemaVersion": 1, "status": "passed", "bundleIdentifier": info["CFBundleIdentifier"],
        "minimumSystemVersion": info["LSMinimumSystemVersion"], "signature": "ad-hoc; deep strict verification passed",
        "captureUsageDescriptionsMatch": capture_usage_keys,
        "captureAudioInputEntitlement": True,
        "developerLibraryDependenciesAbsent": True,
        "relocatedNativeCaptureReplay": capture,
        "relocatedLookup": "passed", "relocatedDecode": "16000 Hz mono PCM16, one second; original preserved",
        "missingHelperFailsClosed": True,
        "runtimeLayout": "all four executables and seven assets resolved inside the relocated app",
        "missingOrLinkedRuntimeFilesRejected": len(required),
        "runtimeAssets": runtime_assets["files"], "engines": engines,
        "runtimeNoticesPreserved": True,
        "directRuntimeNotices": direct_notices,
        "helperSHA256": digest(original_helper), "helperBytes": original_helper.stat().st_size,
        "archive": str(archive.relative_to(ROOT)), "archiveSHA256": digest(archive),
        "productRelease": False, "notarized": False,
        "scope": "Headless relocated package/runtime layout, decoder and native capture-to-owned-WAV replay; no UI, microphone, full model inference, model admission or updater validation",
    }
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
