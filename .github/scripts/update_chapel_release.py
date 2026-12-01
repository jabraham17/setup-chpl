import ast
import json
import os
import re
import subprocess
from pathlib import Path

VERSIONS = re.compile(r"(?m)^[ \t]*versions = (\[[^\n]*\])$")
CONTAINER_VERSIONS = re.compile(r"(?ms)^([ \t]*)container_versions = (\{.*?^[ \t]*\})$")
DISTROS = {"fc": "fedora", "debian": "debian", "el": "rockylinux/rockylinux"}
ARCHES = {"amd64": "x86_64", "arm64": "aarch64"}


def parse(version: str) -> tuple[int, ...]:
    return tuple(map(int, version.split(".")))


def released_containers(version: str, assets: list[str]) -> set[str]:
    """Containers with packages for both portability runner architectures."""
    pattern = re.compile(
        rf"chapel-{re.escape(version)}-1\.(fc|debian|el)([0-9]+)\."
        r"(x86_64|aarch64|amd64|arm64)\.(?:rpm|deb)"
    )
    arches: dict[str, set[str]] = {}
    for asset in assets:
        if match := pattern.fullmatch(asset):
            distro, distro_version, arch = match.groups()
            container = f"{DISTROS[distro]}:{distro_version}"
            arches.setdefault(container, set()).add(ARCHES.get(arch, arch))
    return {c for c, a in arches.items() if a >= {"x86_64", "aarch64"}}


def format_container_versions(indent: str, table: dict) -> str:
    def key(container: str) -> tuple[str, int]:
        name, number = container.rsplit(":", 1)
        return name, int(number)

    lines = ["{"]
    for container in sorted(table, key=key):
        min_v, max_v = table[container]
        max_text = "None" if max_v is None else json.dumps(max_v)
        lines.append(f"{indent}    {json.dumps(container)}: ({json.dumps(min_v)}, {max_text}),")
    lines.append(f"{indent}}}")
    return "\n".join(lines)


def update_ci(content: str, version: str, assets: list[str]) -> str:
    match = VERSIONS.search(content)
    if not match:
        raise ValueError("Could not find versions list")
    versions = json.loads(match.group(1))
    older = [v for v in versions if parse(v) < parse(version)]
    if version not in versions:
        versions.append(version)
        content = content[:match.start(1)] + json.dumps(versions) + content[match.end(1):]
    # Only the newest release defines which containers are still supported.
    if max(versions, key=parse) != version:
        return content

    match = CONTAINER_VERSIONS.search(content)
    if not match:
        raise ValueError("Could not find container_versions table")
    table = ast.literal_eval(match.group(2))
    containers = released_containers(version, assets)
    if not containers:
        raise ValueError(f"No supported portability packages for Chapel {version}")
    for container, (min_v, max_v) in table.items():
        if max_v is None and container not in containers:
            if not older:
                raise ValueError(f"No earlier version supports {container}")
            table[container] = (min_v, max(older, key=parse))
    for container in containers - table.keys():
        table[container] = (version, None)
    formatted = format_container_versions(match.group(1), table)
    return content[:match.start(2)] + formatted + content[match.end(2):]


def main() -> None:
    version = os.environ["VERSION"]
    result = subprocess.run(
        ["gh", "api", f"repos/chapel-lang/chapel/releases/tags/{version}",
         "--jq", "[.assets[].name]"],
        check=True, stdout=subprocess.PIPE, text=True,
    )
    ci = Path(".github/workflows/CI.yml")
    original = ci.read_text()
    updated = update_ci(original, version, json.loads(result.stdout))
    changed = updated != original
    if changed:
        ci.write_text(updated)
    print(f"Chapel {version}: CI {'updated' if changed else 'already up to date'}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        output.write(f"changed={str(changed).lower()}\n")


if __name__ == "__main__":
    main()
