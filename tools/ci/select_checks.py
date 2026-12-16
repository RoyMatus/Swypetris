"""Choose CI checks from changed paths; unknown build inputs get full regression."""

import argparse
import os
import subprocess
from pathlib import Path

from check_plan import (FULL_SOURCES, GROUP_TESTS, LOCAL_VERIFICATION_TOOLS, PACKAGE,
                        SMOKE, SOURCE_GROUPS, build_plan, discover)


def inventory(root):
    sources = {}
    for folder in ("test", "androidTest"):
        for path in (root / "app/src" / folder).rglob("*.kt"):
            sources[path.relative_to(root).as_posix()] = path.read_text(encoding="utf-8-sig")
    production = sorted(p.relative_to(root).as_posix() for p in (root / "app/src/main").rglob("*.kt"))
    return dict(discover(sources), production=production)


def changed_paths(base: str, head: str, root=None) -> list[str]:
    subprocess.run(["git", "cat-file", "-e", f"{base}^{{commit}}"], cwd=root, check=True, capture_output=True)
    result = subprocess.run(
        ["git", "diff", "--name-only", "-z", "--no-renames", base, head, "--"],
        cwd=root, check=True, capture_output=True,
    )
    paths = [os.fsdecode(path) for path in result.stdout.split(b"\0") if path]
    if not paths:
        raise ValueError("No changed paths could be determined")
    return paths


def select(paths: list[str]) -> dict[str, str]:
    return build_plan(paths, inventory(Path.cwd()))["selection"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True)
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        result = select(changed_paths(args.base, args.head))
    except (OSError, subprocess.CalledProcessError, ValueError):
        result = select(["unresolved-change-set"])
    with open(args.output, "a", encoding="utf-8") as output:
        for key, value in result.items():
            output.write(f"{key}={value}\n")
    print(result)


if __name__ == "__main__":
    main()
