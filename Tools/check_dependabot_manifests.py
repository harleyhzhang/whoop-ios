"""Validate a Dependabot dependency update before it runs on the self-hosted runner.

Compares the base and head copies of the dependency manifests and lockfiles and allows
only version changes that resolve from the public registries. Everything else in those
files (npm scripts, overrides, tool configuration, build settings) must stay identical,
so a commit pushed onto a Dependabot branch cannot smuggle code into the local gate.

Usage: check_dependabot_manifests.py BASE_DIR HEAD_DIR FILE...
"""

from __future__ import annotations

import json
import re
import sys
import tomllib
from pathlib import Path
from typing import Any

ALLOWED_FILES = frozenset({"package.json", "package-lock.json", "pyproject.toml", "uv.lock"})
NPM_DEPENDENCY_KEYS = ("dependencies", "devDependencies", "optionalDependencies")
NPM_REGISTRY = "https://registry.npmjs.org/"
PYPI_INDEX = "https://pypi.org/simple"
PYPI_FILES = "https://files.pythonhosted.org/"
NPM_VERSION_SPEC = re.compile(r"[\^~]?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?")
_PEP440_CLAUSE = r"(?:==|>=|<=|~=|!=|<|>)\s*[0-9A-Za-z.*+!-]+"
PYTHON_REQUIREMENT = re.compile(
    r"[A-Za-z0-9][A-Za-z0-9._-]*(?:\[[A-Za-z0-9._,-]+\])?"
    rf"(?:\s*{_PEP440_CLAUSE}(?:\s*,\s*{_PEP440_CLAUSE})*)?"
)


class PolicyError(Exception):
    pass


def _without(document: dict[str, Any], keys: tuple[str, ...]) -> dict[str, Any]:
    return {key: value for key, value in document.items() if key not in keys}


def check_package_json(base: dict[str, Any], head: dict[str, Any]) -> None:
    if _without(base, NPM_DEPENDENCY_KEYS) != _without(head, NPM_DEPENDENCY_KEYS):
        raise PolicyError("package.json changed outside its dependency lists")
    for key in NPM_DEPENDENCY_KEYS:
        section = head.get(key, {})
        if not isinstance(section, dict):
            raise PolicyError(f"package.json {key} is not an object")
        for name, spec in section.items():
            if not isinstance(spec, str) or not NPM_VERSION_SPEC.fullmatch(spec):
                raise PolicyError(f"package.json {name} uses a non-registry spec {spec!r}")


def check_package_lock(head: dict[str, Any]) -> None:
    packages = head.get("packages")
    if not isinstance(packages, dict):
        raise PolicyError("package-lock.json has no packages map")
    for path, entry in packages.items():
        if path == "" or not isinstance(entry, dict):
            continue
        if entry.get("link"):
            raise PolicyError(f"package-lock.json links a local package at {path}")
        resolved = entry.get("resolved")
        if not isinstance(resolved, str) or not resolved.startswith(NPM_REGISTRY):
            raise PolicyError(f"package-lock.json resolves {path} outside the npm registry")
        if not isinstance(entry.get("integrity"), str):
            raise PolicyError(f"package-lock.json has no integrity hash for {path}")


def _python_requirements(document: dict[str, Any]) -> list[object]:
    project = document.get("project", {})
    requirements: list[object] = list(project.get("dependencies", []))
    for group in project.get("optional-dependencies", {}).values():
        requirements.extend(group)
    for group in document.get("dependency-groups", {}).values():
        requirements.extend(group)
    return requirements


def _strip_python_requirements(document: dict[str, Any]) -> dict[str, Any]:
    stripped = _without(document, ("dependency-groups",))
    project = stripped.get("project")
    if isinstance(project, dict):
        stripped["project"] = _without(project, ("dependencies", "optional-dependencies"))
    return stripped


def check_pyproject(base: dict[str, Any], head: dict[str, Any]) -> None:
    if _strip_python_requirements(base) != _strip_python_requirements(head):
        raise PolicyError("pyproject.toml changed outside its dependency lists")
    for requirement in _python_requirements(head):
        if not isinstance(requirement, str) or not PYTHON_REQUIREMENT.fullmatch(requirement):
            raise PolicyError(f"pyproject.toml has a non-registry requirement {requirement!r}")


def _artifact_urls(package: dict[str, Any]) -> list[object]:
    artifacts: list[object] = []
    if "sdist" in package:
        artifacts.append(package["sdist"])
    artifacts.extend(package.get("wheels", []))
    return [a.get("url") if isinstance(a, dict) else None for a in artifacts]


def check_uv_lock(head: dict[str, Any]) -> None:
    for package in head.get("package", []):
        name = package.get("name")
        source = package.get("source")
        if source == {"virtual": "."}:
            continue
        if source != {"registry": PYPI_INDEX}:
            raise PolicyError(f"uv.lock resolves {name} outside PyPI: {source!r}")
        urls = _artifact_urls(package)
        if not urls:
            raise PolicyError(f"uv.lock has no artifacts for {name}")
        for url in urls:
            if not isinstance(url, str) or not url.startswith(PYPI_FILES):
                raise PolicyError(f"uv.lock downloads {name} outside PyPI: {url!r}")


def check_file(name: str, base_dir: Path, head_dir: Path) -> None:
    if name not in ALLOWED_FILES:
        raise PolicyError(f"{name} is not a dependency manifest")
    base_text = (base_dir / name).read_text()
    head_text = (head_dir / name).read_text()
    if name == "package.json":
        check_package_json(json.loads(base_text), json.loads(head_text))
    elif name == "package-lock.json":
        check_package_lock(json.loads(head_text))
    elif name == "pyproject.toml":
        check_pyproject(tomllib.loads(base_text), tomllib.loads(head_text))
    else:
        check_uv_lock(tomllib.loads(head_text))


def main(argv: list[str]) -> int:
    if len(argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    base_dir, head_dir, names = Path(argv[1]), Path(argv[2]), argv[3:]
    try:
        for name in names:
            check_file(name, base_dir, head_dir)
    except (PolicyError, OSError, ValueError) as error:
        print(f"Refusing self-hosted execution: {error}", file=sys.stderr)
        return 1
    print(f"Dependabot dependency update limited to registry versions: {', '.join(names)}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
