#!/bin/bash
# Prepares a copy of Mole to ship inside Sweeper.
#   ./scripts/bundle-mole.sh <out-dir>
#
# Takes Mole from your local git checkout (your fork) and writes:
#   <out-dir>/mole/                     mole, mo, bin/, lib/, LICENSE, README.md
#                                       with bin/analyze-go and bin/status-go
#                                       built for Apple silicon and Intel
#   <out-dir>/Mole-<label>-source.tar.gz
#                                       the matching source, which GPL-3.0
#                                       requires you to offer with the binaries
#   <out-dir>/version                   what was bundled, e.g. V1.70.0-20-g3c18a561
#
#   MOLE_SOURCE  Mole git checkout (default: ../Mole_Fake, then ../Mole)
#   MOLE_REF     branch, tag or commit to ship (default: the commit checked
#                out there, HEAD). Uncommitted changes are never included.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:?usage: bundle-mole.sh <out-dir>}"
# Absolute, because git -C resolves relative paths against the checkout.
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

SOURCE="${MOLE_SOURCE:-}"
if [[ -z "$SOURCE" ]]; then
    for candidate in "$ROOT/../Mole_Fake" "$ROOT/../Mole"; do
        if git -C "$candidate" rev-parse --git-dir > /dev/null 2>&1; then
            SOURCE="$(cd "$candidate" && pwd)"
            break
        fi
    done
fi
if [[ -z "$SOURCE" ]] || ! git -C "$SOURCE" rev-parse --git-dir > /dev/null 2>&1; then
    echo "No Mole checkout found next to Sweeper." >&2
    echo "Clone https://github.com/tw93/Mole, or set MOLE_SOURCE to your checkout." >&2
    exit 1
fi

REF="${MOLE_REF:-HEAD}"
if [[ -n "$(git -C "$SOURCE" status --porcelain --untracked-files=no)" ]]; then
    echo "Note: $SOURCE has uncommitted changes; the bundle uses committed $REF only." >&2
fi
COMMIT="$(git -C "$SOURCE" rev-parse --verify "$REF^{commit}")"
VERSION="$(git -C "$SOURCE" show "$COMMIT:mole" | sed -n 's/^VERSION="\(.*\)"$/\1/p' | head -n 1)"
if [[ -z "$VERSION" ]]; then
    echo "Could not read VERSION from mole at $REF." >&2
    exit 1
fi
# Names the exact commit: V1.70.0 when it is a release, otherwise
# V1.70.0-20-g3c18a561 (20 commits after V1.70.0). Windows CLI tags excluded.
LABEL="$(git -C "$SOURCE" describe --tags --match 'V[0-9]*.[0-9]*.[0-9]*' --exclude '*-windows' "$COMMIT" 2> /dev/null || echo "$VERSION-g${COMMIT:0:8}")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sweeper-mole.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT # SAFE: the mktemp work folder made above
git -C "$SOURCE" archive "$COMMIT" | tar -x -C "$WORK"

# Mole's release flags (pure Go, so cgo cannot raise the minimum macOS
# version; stripped), plus -trimpath: without it Go records this Mac's
# source and module paths, home folder included, for stack traces.
for tool in analyze status; do
    for arch in arm64 amd64; do
        (cd "$WORK" && CGO_ENABLED=0 GOOS=darwin GOARCH="$arch" \
            go build -trimpath -ldflags="-s -w" -o "$WORK/$tool-$arch" "./cmd/$tool")
    done
    lipo -create -output "$WORK/bin/$tool-go" "$WORK/$tool-arm64" "$WORK/$tool-amd64"
done

rm -rf "$OUT/mole" # SAFE: the bundle folder this script owns under its out-dir
mkdir -p "$OUT/mole"
for item in mole mo bin lib LICENSE README.md; do
    ditto "$WORK/$item" "$OUT/mole/$item"
done
chmod +x "$OUT/mole/mole" "$OUT/mole/mo" "$OUT/mole/bin/"*

rm -f "$OUT"/Mole-*-source.tar.gz # SAFE: source archives this script wrote earlier
git -C "$SOURCE" archive --format=tar.gz --prefix="Mole-$LABEL/" \
    -o "$OUT/Mole-$LABEL-source.tar.gz" "$COMMIT"
printf '%s\n' "$LABEL" > "$OUT/version"

# GPL-3.0 section 5(a): a modified copy says so, with a date.
DATE="$(git -C "$SOURCE" show -s --format=%cs "$COMMIT")"
if [[ "$LABEL" =~ ^V[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    NOTE="This is the unmodified Mole $LABEL release."
else
    NOTE="This is a modified Mole, not an official release: commit ${COMMIT:0:12} of $DATE, with changes after ${LABEL%%-*}."
fi
cat > "$OUT/mole/BUILD-INFO.txt" << INFO
Mole $VERSION, bundled with Sweeper ($LABEL).
$NOTE
Mole is free software under the GNU GPL version 3 (see LICENSE).
Upstream project: https://github.com/tw93/Mole
INFO

echo "Bundled Mole $VERSION as $LABEL ($REF, ${COMMIT:0:8}) from $SOURCE"
