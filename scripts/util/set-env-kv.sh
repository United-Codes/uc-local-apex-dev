#!/usr/bin/env bash
# Defines set_env_kv. Source this file, do not run it.

# set_env_kv KEY VALUE — set KEY="VALUE" in .env, updating in place if the key
# already exists or appending it otherwise. Portable across BSD/macOS + GNU sed.
# The sed replacement escapes backslash, ampersand and the pipe delimiter, so a
# value can hold a file path.
set_env_kv() {
  local key="$1" value="$2"
  if grep -qE "^${key}=" .env; then
    local tmp_env escaped
    escaped=${value//\\/\\\\}
    escaped=${escaped//&/\\&}
    escaped=${escaped//|/\\|}
    tmp_env=$(mktemp)
    sed "s|^${key}=.*|${key}=\"${escaped}\"|" .env >"$tmp_env"
    mv "$tmp_env" .env
  else
    echo "${key}=\"${value}\"" >>.env
  fi
}
