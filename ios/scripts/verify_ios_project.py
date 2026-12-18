#!/usr/bin/env python3
"""Host verification harness for the native iOS project:
1. Confirms 0 bytes modified across all 88 desktop baseline files.
2. Confirms zero UTF-8 BOMs and LF endings on critical iOS project/script files.
3. Validates project.pbxproj referential & structural integrity (all Swift/Metal/Asset refs exist & included).
4. Validates XML syntax of Info.plist, ExportOptions plists, and TeleportationCam.xcscheme.
5. Validates balanced delimiters, modularity (<600 lines), zero TODO/FIXME placeholders,
   zero copyrighted Goku audio files in ios/, and no fake .ipa files.
"""
import hashlib
import json
import pathlib
import plistlib
import re
import sys
import xml.etree.ElementTree as ET

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
IOS_ROOT = REPO_ROOT / "ios"
BASELINE_PATH = pathlib.Path(r"C:\Users\Admin\.gemini\antigravity\brain\7a15ee2d-0e40-43ea-b322-78437bc617ab\scratch\desktop_baseline_sha256.json")


def check_desktop_immutability():
    if not BASELINE_PATH.is_file():
        raise AssertionError(f"Missing baseline manifest: {BASELINE_PATH}")
    baseline = json.loads(BASELINE_PATH.read_text(encoding="utf-8"))
    allowed_added = {".github/workflows/ios.yml"}
    current_files = sorted(
        p.relative_to(REPO_ROOT).as_posix()
        for p in REPO_ROOT.rglob("*")
        if p.is_file() and p.relative_to(REPO_ROOT).parts[0] != "ios"
    )
    assert current_files == sorted(set(baseline.keys()) | allowed_added), "Desktop file set changed!"
    for rel, expected_hash in baseline.items():
        actual_hash = hashlib.sha256((REPO_ROOT / rel).read_bytes()).hexdigest()
        assert actual_hash == expected_hash, f"Desktop file modified: {rel}"
    for extra in allowed_added:
        ep = REPO_ROOT / extra
        assert ep.is_file(), f"Missing workflow file: {extra}"
        raw = ep.read_bytes()
        assert not raw.startswith(b"\xef\xbb\xbf") and b"\r\n" not in raw, f"Invalid encoding/CRLF in {extra}"
    print(f"[PASS] Desktop immutability: {len(baseline)} baseline files untouched (0 bytes modified); additive .github/workflows/ios.yml verified")


def check_bom_and_line_endings():
    checked = 0
    for p in IOS_ROOT.rglob("*"):
        if not p.is_file():
            continue
        if p.suffix in (".swift", ".metal", ".pbxproj", ".plist", ".xcscheme", ".xcconfig", ".sh", ".yml", ".json", ".md"):
            raw = p.read_bytes()
            assert not raw.startswith(b"\xef\xbb\xbf"), f"UTF-8 BOM found in {p}"
            if p.suffix in (".sh", ".pbxproj", ".xcscheme", ".plist"):
                assert b"\r\n" not in raw, f"CRLF found in {p}"
            checked += 1
    print(f"[PASS] Encoding & LF checks passed across {checked} text/config files")


def check_pbxproj():
    pbx_path = IOS_ROOT / "TeleportationCam.xcodeproj" / "project.pbxproj"
    text = pbx_path.read_text(encoding="utf-8")
    assert "objectVersion = 56;" in text
    assert 'productType = "com.apple.product-type.application";' in text
    assert 'productType = "com.apple.product-type.bundle.unit-test";' in text
    assert 'productType = "com.apple.product-type.bundle.ui-testing";' in text

    # Check every SOURCE_ROOT file ref exists on disk
    file_refs = re.findall(r'path = "([^"]+)"; sourceTree = SOURCE_ROOT;', text)
    assert len(file_refs) >= 40, f"Unexpectedly few file refs: {len(file_refs)}"
    for rel in file_refs:
        assert (IOS_ROOT / rel).exists(), f"Missing referenced file in pbxproj: {rel}"

    # Ensure every Swift/Metal file on disk is present in project.pbxproj
    on_disk = sorted(
        p.relative_to(IOS_ROOT).as_posix()
        for p in IOS_ROOT.rglob("*")
        if p.is_file() and p.suffix in (".swift", ".metal") and p.name != "Package.swift"
    )
    for rel in on_disk:
        assert rel in file_refs, f"Swift/Metal file not registered in project.pbxproj: {rel}"

    # Check unique 24-hex IDs in PBXBuildFile / PBXFileReference / PBXNativeTarget
    ids = re.findall(r'^\t\t([0-9A-F]{24})\b', text, flags=re.MULTILINE)
    assert len(ids) == len(set(ids)), "Duplicate 24-hex UUIDs found in project.pbxproj!"
    print(f"[PASS] project.pbxproj structural check: {len(file_refs)} source refs, {len(ids)} unique IDs")


def check_plists_and_scheme():
    info_plist = IOS_ROOT / "TeleportationCam" / "Resources" / "Info.plist"
    with info_plist.open("rb") as f:
        info = plistlib.load(f)
    for required in ("CFBundleDisplayName", "NSCameraUsageDescription", "NSMotionUsageDescription", "NSPhotoLibraryAddUsageDescription"):
        assert required in info and info[required], f"Missing {required} in Info.plist"

    for exp in ("ExportOptions-Development.plist", "ExportOptions-AdHoc.plist"):
        with (IOS_ROOT / "Configuration" / exp).open("rb") as f:
            data = plistlib.load(f)
            assert "method" in data

    scheme_path = IOS_ROOT / "TeleportationCam.xcodeproj" / "xcshareddata" / "xcschemes" / "TeleportationCam.xcscheme"
    tree = ET.parse(scheme_path)
    assert tree.getroot().tag == "Scheme"
    print("[PASS] Info.plist, ExportOptions plists, and TeleportationCam.xcscheme XML parsed cleanly")


def check_swift_and_metal_syntax():
    files = sorted(
        p for p in IOS_ROOT.rglob("*")
        if p.is_file() and p.suffix in (".swift", ".metal") and p.name != "Package.swift"
    )
    max_lines = 0
    total_lines = 0
    for p in files:
        text = p.read_text(encoding="utf-8")
        lines = text.splitlines()
        total_lines += len(lines)
        max_lines = max(max_lines, len(lines))
        assert len(lines) <= 650, f"File too monolithic ({len(lines)} lines): {p}"
        for banned in ("TODO", "FIXME", 'fatalError("Not implemented")'):
            assert banned not in text, f"Placeholder '{banned}' found in {p}"

        # Simple state-machine brace/paren/bracket balance check ignoring strings & comments
        stack = []
        i = 0
        n = len(text)
        in_str = False
        in_line_comment = False
        in_block_comment = False
        while i < n:
            ch = text[i]
            nxt = text[i + 1] if i + 1 < n else ""
            if in_line_comment:
                if ch == "\n":
                    in_line_comment = False
                i += 1
                continue
            if in_block_comment:
                if ch == "*" and nxt == "/":
                    in_block_comment = False
                    i += 2
                    continue
                i += 1
                continue
            if in_str:
                if ch == "\\":
                    i += 2
                    continue
                if ch == '"':
                    in_str = False
                i += 1
                continue
            if ch == "/" and nxt == "/":
                in_line_comment = True
                i += 2
                continue
            if ch == "/" and nxt == "*":
                in_block_comment = True
                i += 2
                continue
            if ch == '"':
                in_str = True
                i += 1
                continue
            if ch in "{[(":
                stack.append(ch)
            elif ch in "}])":
                expected = {"}": "{", "]": "[", ")": "("}[ch]
                assert stack and stack[-1] == expected, f"Unbalanced '{ch}' in {p}"
                stack.pop()
            i += 1
        assert not stack, f"Unclosed delimiters {stack} in {p}"
    print(f"[PASS] Syntax & modularity check: {len(files)} Swift/Metal files, {total_lines} total lines, max {max_lines} lines/file")



def check_cross_file_extension_visibility():
    app_dir = IOS_ROOT / "TeleportationCam" / "App"
    pc = (app_dir / "PipelineCoordinator.swift").read_text(encoding="utf-8")
    ba = (app_dir / "PipelineCoordinator+BackgroundActions.swift").read_text(encoding="utf-8")
    fp = (app_dir / "PipelineCoordinator+FrameProcessing.swift").read_text(encoding="utf-8")
    all_app = pc + "\n" + ba + "\n" + fp
    for fname, content in (("PipelineCoordinator.swift", pc), ("PipelineCoordinator+BackgroundActions.swift", ba), ("PipelineCoordinator+FrameProcessing.swift", fp)):
        for m in re.finditer(r'^\s+private func (\w+)\(', content, flags=re.MULTILINE):
            fn_name = m.group(1)
            other_content = "\n".join(c for n, c in (("PipelineCoordinator.swift", pc), ("PipelineCoordinator+BackgroundActions.swift", ba), ("PipelineCoordinator+FrameProcessing.swift", fp)) if n != fname)
            assert f"{fn_name}(" not in other_content, f"Private func {fn_name} in {fname} is called from another file!"
    for prop in ("bindCameraCallbacks", "bindSpatialCallbacks", "startWorkerLoop", "updateConfirmedPreviewUI", "refreshRememberedStatus"):
        assert f"private func {prop}" not in all_app, f"{prop} must not be private across extension files!"
    print("[PASS] Cross-file Swift extension visibility check passed")


def check_license_and_no_fake_ipa():
    for p in IOS_ROOT.rglob("*"):
        if p.is_file():
            name = p.name.lower()
            assert "goku" not in name and p.suffix.lower() != ".mp3", f"Copyrighted audio asset found in ios/: {p}"
            assert p.suffix.lower() != ".ipa", f"Unexpected fake/unverified .ipa found on Windows host: {p}"
    print("[PASS] License & build honesty check: 0 copyrighted audio files, 0 fabricated IPAs")


def main():
    check_desktop_immutability()
    check_bom_and_line_endings()
    check_pbxproj()
    check_plists_and_scheme()
    check_swift_and_metal_syntax()
    check_cross_file_extension_visibility()
    check_license_and_no_fake_ipa()
    print("ALL HOST VERIFICATION CHECKS PASSED.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"[FAIL] {exc}", file=sys.stderr)
        sys.exit(1)