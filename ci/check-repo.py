#!/usr/bin/env python3
"""Static checks for this repository's skeleton: YAML, TOML, plist, shell.

Deliberately dependency-light. PyYAML is used when present (CI installs it);
note the classic GitHub Actions pitfall that a bare `on:` key parses as the
boolean True in YAML 1.1, which is why our workflows quote "on" and why this
checker accepts either key.
"""
import plistlib
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
errors: list[str] = []


def check_yaml() -> None:
    try:
        import yaml
    except ImportError:
        errors.append("PyYAML not installed; cannot validate workflows")
        return
    workflows = sorted((ROOT / ".github" / "workflows").glob("*.yml"))
    if not workflows:
        errors.append("no workflows found")
    for path in workflows:
        try:
            data = yaml.safe_load(path.read_text())
        except Exception as exc:  # noqa: BLE001 - report and continue
            errors.append(f"{path.name}: YAML parse failed: {exc}")
            continue
        if not isinstance(data, dict):
            errors.append(f"{path.name}: top level is not a mapping")
            continue
        if "on" not in data and True not in data:
            errors.append(f"{path.name}: missing trigger key")
        if not data.get("jobs"):
            errors.append(f"{path.name}: missing jobs")
        else:
            for name, job in data["jobs"].items():
                if "runs-on" not in job or "steps" not in job:
                    errors.append(f"{path.name}: job {name} lacks runs-on/steps")
        print(f"yaml ok: {path.relative_to(ROOT)}")


def check_toml() -> None:
    for path in [ROOT / "Cargo.toml", ROOT / "engine" / "UPSTREAM.toml",
                 *sorted(ROOT.glob("crates/*/Cargo.toml"))]:
        try:
            tomllib.loads(path.read_text())
            print(f"toml ok: {path.relative_to(ROOT)}")
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{path}: TOML parse failed: {exc}")
    pin = tomllib.loads((ROOT / "engine" / "UPSTREAM.toml").read_text())
    commit = pin.get("commit", "")
    if len(commit) != 40 or any(c not in "0123456789abcdef" for c in commit):
        errors.append("engine/UPSTREAM.toml: commit is not a full SHA")


def check_plist() -> None:
    path = ROOT / "ios" / "LEC" / "LEC" / "Info.plist"
    try:
        data = plistlib.loads(path.read_bytes())
    except Exception as exc:  # noqa: BLE001
        errors.append(f"Info.plist parse failed: {exc}")
        return
    orientations = data.get("UISupportedInterfaceOrientations", [])
    # Launcher portrait-locked, game landscape-locked (2026-12-17):
    # Info.plist must allow both sides; the locks live in the shell
    # view controllers and the engine window (patch 0007).
    needed = {"UIInterfaceOrientationPortrait",
              "UIInterfaceOrientationLandscapeLeft",
              "UIInterfaceOrientationLandscapeRight"}
    if set(orientations) != needed:
        errors.append("Info.plist: orientations must be portrait + both landscapes")
    print("plist ok: ios/LEC/LEC/Info.plist")


def check_workflow_script_refs() -> None:
    """Every ci/*.sh a workflow invokes must exist in the repo.

    Catches the workflow/scripts landing out of sync (workflow files
    travel via the GitHub website, scripts via the connector)."""
    import re
    for path in sorted((ROOT / ".github" / "workflows").glob("*.yml")):
        for ref in sorted(set(re.findall(r"ci/[\w.-]+\.sh", path.read_text()))):
            if not (ROOT / ref).is_file():
                errors.append(f"{path.name}: references missing {ref}")
    print("workflow ci/ script references ok")


def check_shell() -> None:
    for path in sorted((ROOT / "ci").glob("*.sh")):
        result = subprocess.run(["bash", "-n", str(path)],
                                capture_output=True, text=True)
        if result.returncode:
            errors.append(f"{path.name}: bash -n failed: {result.stderr.strip()}")
        else:
            print(f"bash -n ok: {path.relative_to(ROOT)}")


def check_pbxproj_references() -> None:
    """Every source file named in the project must exist, and vice versa."""
    project = ROOT / "ios" / "LEC" / "LEC.xcodeproj" / "project.pbxproj"
    text = project.read_text()
    sources = sorted((ROOT / "ios" / "LEC" / "LEC").glob("*.swift"))
    for source in sources:
        if source.name not in text:
            errors.append(f"project.pbxproj does not reference {source.name}")
    for name in ("Info.plist", "app.lec.launcher", "IPHONEOS_DEPLOYMENT_TARGET"):
        if name not in text:
            errors.append(f"project.pbxproj missing {name}")
    if text.count("{") != text.count("}") or text.count("(") != text.count(")"):
        errors.append("project.pbxproj: unbalanced braces/parentheses")
    print("pbxproj references ok (not an Xcode build)")


if __name__ == "__main__":
    check_yaml()
    check_toml()
    check_plist()
    check_workflow_script_refs()
    check_shell()
    check_pbxproj_references()
    if errors:
        print("\nFAILURES:", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        sys.exit(1)
    print("\nAll static checks passed.")
