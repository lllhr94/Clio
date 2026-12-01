#!/usr/bin/env python3
"""Restore deterministic git commit mtimes so Xcode/SPM incremental caches stay valid on CI runners."""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path


def run_git(args: list[str], cwd: Path) -> str:
    return subprocess.check_output(
        ["git", "-c", "core.quotepath=false", *args],
        cwd=cwd,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


def restore_repo_mtimes(root: Path, prefixes: list[str]) -> None:
    tracked = [
        line.strip()
        for line in run_git(["ls-files", "--", *prefixes], cwd=root).splitlines()
        if line.strip()
    ]
    if not tracked:
        return

    file_ts: dict[str, int] = {}
    current_ts: int | None = None
    oldest_ts: int | None = None

    log_out = run_git(["log", "--format=COMMIT %ct", "--name-only", "--", *prefixes], cwd=root)
    for raw in log_out.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("COMMIT "):
            try:
                current_ts = int(line.split()[1])
                oldest_ts = current_ts
            except (IndexError, ValueError):
                current_ts = None
            continue
        if current_ts is not None and line not in file_ts:
            file_ts[line] = current_ts

    fallback_ts = oldest_ts or 1700000000
    updated = 0
    for rel in tracked:
        path = root / rel
        if not path.is_file() or path.is_symlink():
            continue
        ts = file_ts.get(rel, fallback_ts)
        os.utime(path, (ts, ts))
        updated += 1
    print(f"Restored git mtimes for {updated} tracked files (fallback={fallback_ts}).")


def clamp_xcodegen_outputs(root: Path) -> None:
    """Keep regenerated Xcode project & plists at a deterministic mtime unless project.yml or file list changed."""
    candidates: list[int] = []
    for cmd in (
        ["log", "-1", "--format=%ct", "--", "App/project.yml"],
        ["log", "-1", "--diff-filter=ADR", "--format=%ct", "--", "App"],
    ):
        out = run_git(cmd, cwd=root).strip()
        if out.isdigit():
            candidates.append(int(out))

    ts = max(candidates) if candidates else 1700000000
    targets = [
        root / "App/Clio.xcodeproj/project.pbxproj",
        root / "App/Info.plist",
        root / "App/ClioWidget-Info.plist",
        root / "App/ClioShare-Info.plist",
    ]
    touched = 0
    for path in targets:
        if path.is_file():
            os.utime(path, (ts, ts))
            touched += 1
    print(f"Clamped {touched} xcodegen outputs to mtime={ts}.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", action="store_true", help="Restore tracked file mtimes under App and AgentKit")
    parser.add_argument("--post-xcodegen", action="store_true", help="Clamp generated Xcode project/plist mtimes")
    args = parser.parse_args()

    root = Path(run_git(["rev-parse", "--show-toplevel"], cwd=Path.cwd()).strip())
    if args.repo:
        restore_repo_mtimes(root, ["App", "AgentKit"])
    if args.post_xcodegen:
        clamp_xcodegen_outputs(root)
    return 0


if __name__ == "__main__":
    sys.exit(main())
