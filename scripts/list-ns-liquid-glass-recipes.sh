#!/bin/zsh
set -euo pipefail

for tool in dyld_info strings python3 sw_vers; do
  if ! command -v "$tool" >/dev/null; then
    print -u2 "Missing $tool; run this command on macOS with the Xcode command-line tools."
    exit 1
  fi
done

framework=/System/Library/PrivateFrameworks/DesignLibrary.framework/DesignLibrary
cache_dir=/System/Volumes/Preboot/Cryptexes/OS/System/Library/dyld
[[ -d "$cache_dir" ]] || { print -u2 "No dyld shared cache at $cache_dir"; exit 1; }

python3 -I - "$framework" "$cache_dir" "$(sw_vers -productVersion)" <<'PY'
import collections
import pathlib
import platform
import re
import subprocess
import sys

framework, cache_dir, version = sys.argv[1:]
case_symbol = re.compile(
    r"0x([0-9A-Fa-f]+)\s+_?\$s13DesignLibrary21GlassMaterialProvider"
    r"V7VariantO[0-9]+([A-Za-z]+)yA2EmFWC\b"
)
try:
    exports = subprocess.check_output(
        ["dyld_info", "-exports", framework], text=True, stderr=subprocess.PIPE
    )
except (OSError, subprocess.CalledProcessError) as exc:
    sys.exit(f"Cannot inspect DesignLibrary exports: {exc}")

variants = sorted(
    (int(match.group(1), 16), match.group(2))
    for line in exports.splitlines()
    if (match := case_symbol.search(line))
)
if not variants or any(right[0] - left[0] != 4 for left, right in zip(variants, variants[1:])):
    sys.exit("Cannot identify contiguous DesignLibrary variant case accessors")

arch = "arm64e" if platform.machine() == "arm64" else "x86_64"
caches = sorted(
    pathlib.Path(cache_dir).glob(f"dyld_shared_cache_{arch}.[0-9][0-9]*"),
    key=lambda path: (not path.name.endswith(".05"), path.name),
)
if not caches:
    sys.exit(f"Cannot find {arch} dyld shared-cache pieces in {cache_dir}")

prefix = ("default", "lockscreenControls", "lockscreenNotifications")
subvariants = None
for cache in caches:
    process = subprocess.Popen(
        ["strings", "-a", "-n", "3", str(cache)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    recent = collections.deque(maxlen=len(prefix))
    names = None
    for line in process.stdout:
        name = line.rstrip("\n")
        if names is None:
            recent.append(name)
            if tuple(recent) == prefix:
                names = list(recent)
        elif name == "reduced":
            subvariants = names
            break
        elif not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name) or len(names) >= 256:
            break
        else:
            names.append(name)
    if subvariants is not None:
        process.terminate()
    process.communicate()
    if subvariants is not None:
        break
    if process.returncode != 0:
        sys.exit(f"Could not read {cache}: strings exited {process.returncode}")

if not subvariants or len(set(subvariants)) != len(subvariants):
    sys.exit("Could not identify a contiguous subvariant-name table in the local cache")

print(f"Observed private Liquid Glass recipes on macOS {version} ({arch}):")
print(f"\nVariant case accessors ({len(variants)}; index is observed order):")
for index, (_, name) in enumerate(variants):
    print(f"  {index:2d}  {name}")
print(f"\nSubvariant-name table ({len(subvariants)}; names are not enum cases):")
for name in subvariants:
    print(f"  {name}")
print("\nPrivate, version-dependent observations; values and pairings are not guaranteed.")
PY
