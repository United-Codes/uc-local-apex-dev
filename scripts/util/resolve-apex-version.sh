#!/usr/bin/env bash
# Defines absolutize_apex_value and validate_apex_value. Source this file.

# absolutize_apex_value VALUE — print VALUE. A relative path becomes absolute
# (local-26ai.sh changes into the repo directory, so resolve against the
# directory the user started in). latest, none and X.Y stay as they are.
absolutize_apex_value() {
  local v="$1"
  case "$v" in
  latest | none) printf '%s\n' "$v" ;;
  /*) printf '%s\n' "$v" ;;
  *)
    if [[ "$v" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
      printf '%s\n' "$v"
    else
      printf '%s\n' "${ORIGINAL_PWD:-$PWD}/$v"
    fi
    ;;
  esac
}

# validate_apex_value VALUE — return 0 if VALUE is latest, none, X.Y, an
# existing .zip file or a directory with apexins.sql. Print the reason to
# stderr and return 1 otherwise. VALUE must be absolute (see above).
validate_apex_value() {
  local v="$1"
  case "$v" in
  latest | none) return 0 ;;
  esac
  if [[ "$v" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
    return 0
  fi
  if [ -d "$v" ]; then
    if [ ! -f "$v/apexins.sql" ]; then
      echo "Error: $v is a directory but has no apexins.sql." >&2
      return 1
    fi
    return 0
  fi
  if [ -f "$v" ]; then
    case "$v" in
    *.zip) ;;
    *)
      echo "Error: $v is a file but not a .zip file." >&2
      return 1
      ;;
    esac
    if [ ! -r "$v" ]; then
      echo "Error: cannot read $v." >&2
      return 1
    fi
    return 0
  fi
  echo "Error: invalid APEX value '$v'. Use latest, a version like 24.2, a .zip file, a directory or none." >&2
  return 1
}
