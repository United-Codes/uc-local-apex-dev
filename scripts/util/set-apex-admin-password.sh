#!/usr/bin/env bash
# Set the APEX INTERNAL ADMIN password to ORACLE_PASSWORD from .env.
# Needs ./apex/apxchpwd.sql, so run it after apexins.sql, from the repo root.

set -e

source ./scripts/util/load_env.sh

ADMIN_PWD=$ORACLE_PASSWORD
echo "Setting the APEX Internal ADMIN password to the ORACLE_PASSWORD from .env (reused)"
if [ ! -f ./apex/apxchpwd.sql ]; then
  echo "ERROR: ./apex/apxchpwd.sql not found — APEX install may not have completed." >&2
  exit 1
fi
echo -e "ADMIN\nADMIN\n$ADMIN_PWD" | sql -name "$DB_CONN_NAME" @apex/apxchpwd.sql
