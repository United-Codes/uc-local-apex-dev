#!/usr/bin/env bash
# desc: Stop database account passwords from expiring

set -e

source ./scripts/util/load_env.sh
source ./scripts/util/apex-installed.sh

# -S hides the SQLcl banner, "feedback off" hides the "Profile altered" and
# "PL/SQL procedure successfully completed" lines. Errors still show.
sql -S -name "$DB_CONN_NAME" <<SQL
set feedback off
alter profile default limit password_life_time unlimited;
SQL

if apex_installed; then
  sql -S -name "$DB_CONN_NAME" <<SQL
set feedback off
begin
  -- APEX workspace account lifetime via the supported public API instead of
  -- poking wwv_flow_platform_prefs directly. 9999 is the max the API allows
  -- (validated against [1-9][0-9]{0,3}); ~27 years, i.e. effectively never for
  -- a dev environment. The old direct table update used 10000 to bypass this.
  apex_instance_admin.set_parameter('ACCOUNT_LIFETIME_DAYS', 9999);
  commit;
end;
/
SQL
  echo "Disabled password expiration for DB accounts (default profile) and APEX workspace accounts."
else
  echo "Disabled password expiration for DB accounts (default profile). APEX is not installed."
fi
