#!/usr/bin/env bash
# Defines apex_installed. Source this file, do not run it.
# It needs the sql() wrapper and DB_CONN_NAME from load_env.sh.

# apex_installed — return 0 if an APEX schema (APEX_nnnnnn) exists, else 1.
# The versioned schema exists only after apexins.sql has run. A failed query
# counts as "not installed".
apex_installed() {
  local out
  out=$(sql -S -name "$DB_CONN_NAME" <<'SQL' 2>/dev/null || true
set heading off feedback off pagesize 0
select count(*) from dba_users where regexp_like(username, '^APEX_[0-9]+$');
exit
SQL
  )
  printf '%s\n' "$out" | grep -qxE '[[:space:]]*[1-9][0-9]*[[:space:]]*'
}
