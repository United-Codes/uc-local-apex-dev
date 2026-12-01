#!/usr/bin/env bash
# Usage: stage-import.sh <export_dir>
# Copy a backup export (the output of backup-all.sh) into ./backups/import. That is
# where import-all.sh reads from. Run it from the repository root.
#
# The old content of ./backups/import is deleted first, so no file of an earlier
# import is left. Dumps of the *_bkp.dmp kind and empty dumps are not copied. The
# apex/bkp folder is not copied either.

set -e

EXPORT_DIR="${1:-}"
if [ -z "$EXPORT_DIR" ] || [ ! -d "$EXPORT_DIR" ]; then
  echo "Usage: $0 <export_dir>" >&2
  exit 1
fi
EXPORT_DIR="${EXPORT_DIR%/}"

shopt -s nullglob
good_dumps=()
for f in "$EXPORT_DIR"/*.dmp; do
  case "$f" in *_bkp.dmp) continue ;; esac
  [ -s "$f" ] && good_dumps+=("$f")
done
shopt -u nullglob
if [ ${#good_dumps[@]} -eq 0 ]; then
  echo "Error: no dump file in $EXPORT_DIR. Nothing was changed." >&2
  exit 1
fi

mkdir -p ./backups/import
rm -rf ./backups/import/apex ./backups/import/ords ./backups/import/recovery ./backups/import/logs
rm -f ./backups/import/*.dmp ./backups/import/*.log
for f in "${good_dumps[@]}"; do
  cp "$f" ./backups/import/
done
for d in ords recovery; do
  [ -d "$EXPORT_DIR/$d" ] && cp -R "$EXPORT_DIR/$d" "./backups/import/$d"
done
if [ -d "$EXPORT_DIR/apex" ]; then
  mkdir -p ./backups/import/apex
  for d in "$EXPORT_DIR"/apex/*/; do
    [ "$(basename "$d")" = "bkp" ] && continue
    # No trailing slash: BSD/macOS cp copies only the CONTENTS of "dir/", which
    # flattened every apex/<schema>/ folder into apex/ and lost the APEX import.
    cp -R "${d%/}" ./backups/import/apex/
  done
fi
exit 0
