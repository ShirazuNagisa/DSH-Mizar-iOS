#!/bin/bash
#
# Copy the fixtures DSH-MizarTests reads from the checkout into the test bundle.
#
# Why: Xcode Cloud's test action runs in two phases -- `build-for-testing`, then
# `test-without-building` -- and Apple states the source checkout is not
# available in the second one. Anything resolved through `#filePath` (the
# snapshot reference PNGs and every file `AppSourceContract` reads) is therefore
# missing there, which is exactly the 118 failures of 2026-12-11. The test
# bundle itself is carried into that phase, so the fixtures travel with it.
#
# Layout inside the bundle, matching what the tests expect:
#   <bundle>/__Snapshots__/*.png            -> SnapshotHarness.referenceDirectory
#   <bundle>/ci-source/DSH-Mizar/**.swift   -> AppSourceContract.iosRoot
#
# Invoked by the "Copy CI fixtures" build phase on DSH-MizarTests. It is also
# runnable by hand, which is how it is checked without a build:
#   MIZAR_FIXTURE_DEST=/tmp/fixtures scripts/copy-ci-fixtures.sh
#
# Only *.swift and the localisation tables are copied: the contracts read
# source text and pinned copy, and the whole DSH-Mizar directory would pull in
# images the tests never open.

set -euo pipefail

ROOT="${SRCROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DEST="${MIZAR_FIXTURE_DEST:-${TARGET_BUILD_DIR:?TARGET_BUILD_DIR unset (run outside Xcode?)}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?UNLOCALIZED_RESOURCES_FOLDER_PATH unset}}"

SNAPSHOTS="$ROOT/DSH-MizarTests/Snapshots/__Snapshots__"
APP_SOURCES="$ROOT/DSH-Mizar"

if [ ! -d "$SNAPSHOTS" ]; then
  echo "copy-ci-fixtures: no references at $SNAPSHOTS" >&2
  exit 1
fi
if [ ! -d "$APP_SOURCES" ]; then
  echo "copy-ci-fixtures: no app sources at $APP_SOURCES" >&2
  exit 1
fi

rm -rf "$DEST/__Snapshots__" "$DEST/ci-source"
mkdir -p "$DEST/__Snapshots__" "$DEST/ci-source/DSH-Mizar"

cp -R "$SNAPSHOTS/." "$DEST/__Snapshots__/"

# Copy only what the contracts read: source text, and the localisation tables
# that pin user-facing copy. The whole DSH-Mizar directory would pull in images
# no test opens.
(
  cd "$APP_SOURCES"
  find . \( -name '*.swift' -o -name '*.strings' -o -name '*.xcstrings' -o -name '*.plist' \) -print \
    | while IFS= read -r file; do
      mkdir -p "$DEST/ci-source/DSH-Mizar/$(dirname "$file")"
      cp "$file" "$DEST/ci-source/DSH-Mizar/$file"
    done
)

refs=$(find "$DEST/__Snapshots__" -name '*.png' | wc -l | tr -d ' ')
sources=$(find "$DEST/ci-source" -type f | wc -l | tr -d ' ')
echo "copy-ci-fixtures: $refs reference PNGs, $sources app source files -> $DEST"
echo "copy-ci-fixtures: $refs reference PNGs, $sources app sources -> $DEST"

if [ "$refs" -eq 0 ] || [ "$sources" -eq 0 ]; then
  echo "copy-ci-fixtures: nothing was copied" >&2
  exit 1
fi
