#!/usr/bin/env bash
# Print the path of the Zig compiler that .zigversion pins.
# Set ZIG to choose an executable; its version must still match.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
version=$(tr -d '[:space:]' < "$root/.zigversion")
if [[ -n "${ZIG:-}" ]]; then
    candidates=("$ZIG")
else
    candidates=(zig "$HOME/.local/share/zig/$version/zig")
    if command -v brew >/dev/null 2>&1; then
        cellar=$(brew --cellar)
        candidates+=("$cellar/zig/$version/bin/zig" "$cellar/zig@${version%.*}/$version/bin/zig")
    fi
fi
for candidate in "${candidates[@]}"; do
    path=$(command -v "$candidate") || continue
    if [[ $("$path" version) == "$version" ]]; then
        # A build may change its working directory after resolving the path.
        printf '%s/%s\n' "$(cd "$(dirname "$path")" && pwd)" "$(basename "$path")"
        exit 0
    fi
done
printf 'Zig %s is required. Install it (brew install zig, or https://ziglang.org/download/) or set ZIG to its path.\n' "$version" >&2
exit 1
