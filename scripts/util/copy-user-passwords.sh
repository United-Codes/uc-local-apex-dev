#!/usr/bin/env bash
# Usage: copy-user-passwords.sh <source_env_file> <target_env_file>
# Append every <NAME>_USER_PASSWORD= line of the source file to the target file,
# if the target does not have that key yet. Print the names of the copied keys.
#
# Only these keys are copied. ORACLE_PASSWORD and every other key stay out: they
# belong to the instance, and a second instance has its own. A key that exists
# in the target is never changed, so the target keeps its passwords.

set -e

SRC="${1:-}"
DST="${2:-}"
if [ ! -f "$SRC" ] || [ ! -f "$DST" ]; then
  echo "Usage: $0 <source_env_file> <target_env_file>" >&2
  exit 1
fi

copied=0
while IFS= read -r line || [ -n "$line" ]; do
  [[ "$line" =~ ^([A-Za-z0-9_]+_USER_PASSWORD)= ]] || continue
  key="${BASH_REMATCH[1]}"
  grep -q "^${key}=" "$DST" && continue
  # The last line of an .env file can lack its newline. Do not join two keys.
  [ -n "$(tail -c1 "$DST")" ] && echo >>"$DST"
  printf '%s\n' "$line" >>"$DST"
  echo "  copied $key"
  copied=$((copied + 1))
done <"$SRC"

[ "$copied" -eq 0 ] && echo "  no new password keys to copy"
exit 0
