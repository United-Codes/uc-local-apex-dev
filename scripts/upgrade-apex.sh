#!/usr/bin/env bash
# desc: Install or upgrade APEX (latest, a version like 24.2, a .zip file or a folder: --apex <value>)

set -e

usage() {
  cat <<'USAGE'
Usage: local-26ai.sh upgrade-apex [--apex <value>]

  --apex <value>   The APEX to install. One of:
                     latest        the newest release (default)
                     24.2          a release number, downloaded from Oracle
                     <file>.zip    a local APEX zip file
                     <directory>   an unzipped APEX folder (has apexins.sql)
                   If you do not use --apex, APEX_VERSION from .env is used.
                   With --apex, a successful install saves the value in .env.
USAGE
  exit 1
}

APEX_ARG=""
while [[ $# -gt 0 ]]; do
  case $1 in
  --apex)
    [ -n "${2:-}" ] || { echo "Error: --apex needs a value" >&2; usage; }
    APEX_ARG="$2"
    shift 2
    ;;
  -h | --help)
    usage
    ;;
  *)
    echo "Error: Unknown parameter '$1'" >&2
    usage
    ;;
  esac
done

source ./scripts/util/load_env.sh
source ./scripts/util/get_ws_settings.sh
source ./scripts/util/set-env-kv.sh
source ./scripts/util/apex-installed.sh
source ./scripts/util/resolve-apex-version.sh

# An explicit --apex wins over .env. A path is stored as an absolute path.
APEX_SRC=$(absolutize_apex_value "${APEX_ARG:-${APEX_VERSION:-latest}}")

if [ "$APEX_SRC" = "none" ]; then
  echo "Error: APEX_VERSION is none, so there is nothing to install." >&2
  echo "Run ./local-26ai.sh upgrade-apex --apex <version> to choose an APEX." >&2
  exit 1
fi
validate_apex_value "$APEX_SRC" || exit 1

# Kinds of source: url (latest or X.Y), zip, dir.
APEX_URL=""
if [ "$APEX_SRC" = "latest" ]; then
  APEX_URL="https://download.oracle.com/otn_software/apex/apex-latest.zip"
  APEX_KIND=url
elif [[ "$APEX_SRC" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
  APEX_URL="https://download.oracle.com/otn_software/apex/apex_${APEX_SRC}.zip"
  APEX_KIND=url
elif [ -d "$APEX_SRC" ]; then
  APEX_KIND=dir
else
  APEX_KIND=zip
fi

# Check the download before anything is deleted or changed. A wrong version
# number must stop here, not after the old staging folder is gone.
if [ "$APEX_KIND" = "url" ]; then
  echo "Checking $APEX_URL"
  if command -v curl >/dev/null 2>&1; then
    check_ok=true
    curl -fsIL "$APEX_URL" >/dev/null || check_ok=false
  elif command -v wget >/dev/null 2>&1; then
    check_ok=true
    wget --spider -q "$APEX_URL" || check_ok=false
  else
    echo "Error: neither curl nor wget is installed. Please install one of them and re-run." >&2
    exit 1
  fi
  if [ "$check_ok" != true ]; then
    echo "Error: cannot download $APEX_URL. Check the version number and the network." >&2
    exit 1
  fi
fi

# A first install differs from an upgrade: it also sets the ADMIN password and
# creates the purge job. Decide it now, before apexins.sql creates the schema.
FRESH_INSTALL=true
INSTALLED_VERSION=""
if apex_installed; then
  FRESH_INSTALL=false
  INSTALLED_VERSION=$(sql -S -name "$DB_CONN_NAME" <<'SQL' 2>/dev/null | grep -oE '^[[:space:]]*[0-9]+\.[0-9]+(\.[0-9]+)*' | head -1 | tr -d '[:space:]' || true
set heading off feedback off pagesize 0
select version_no from apex_release;
exit
SQL
  )
fi

# check_downgrade X.Y — stop if X.Y is older than the installed APEX.
# The same version is fine: it is a reinstall. Without a known installed version
# the check cannot run, so it only warns.
check_downgrade() {
  local target="$1"
  [ "$FRESH_INSTALL" = true ] && return 0
  if [ -z "$INSTALLED_VERSION" ]; then
    echo "Warning: cannot read the installed APEX version. Skipping the downgrade check." >&2
    return 0
  fi
  local inst_major inst_minor tgt_major tgt_minor
  IFS=. read -r inst_major inst_minor _ <<<"$INSTALLED_VERSION"
  IFS=. read -r tgt_major tgt_minor _ <<<"$target"
  if [ $((10#$tgt_major * 1000 + 10#$tgt_minor)) -lt $((10#$inst_major * 1000 + 10#$inst_minor)) ]; then
    echo "Error: APEX cannot be downgraded in place (installed $inst_major.$inst_minor, requested $tgt_major.$tgt_minor)." >&2
    exit 1
  fi
}

# For X.Y the target is known now. Check before the large download.
if [[ "$APEX_SRC" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
  check_downgrade "$APEX_SRC"
fi

# Only clear the download staging dir here. Do NOT wipe ./apex-images up front:
# if a later step fails, a pre-emptive delete leaves the running ORDS with no
# static files (/i/). apex-images is repopulated from the fresh ./apex only after
# apexins.sql succeeds (below).
STAGING_SAME=false
if [ "$APEX_KIND" = "dir" ] && [ -d ./apex ] && [ "$(cd "$APEX_SRC" && pwd -P)" = "$(cd ./apex && pwd -P)" ]; then
  STAGING_SAME=true
fi

if [ "$STAGING_SAME" = true ]; then
  echo "Using the APEX folder ./apex as it is"
else
  rm -rf ./apex || true
fi

case "$APEX_KIND" in
url)
  echo "Downloading APEX"
  APEX_ZIP="./$(basename "$APEX_URL")"
  if command -v curl >/dev/null 2>&1; then
    curl -fL -o "$APEX_ZIP" "$APEX_URL"
  else
    wget -O "$APEX_ZIP" "$APEX_URL"
  fi
  unzip -qo "$APEX_ZIP"
  # Only the downloaded zip is deleted. A zip that the user gave stays.
  rm -f "$APEX_ZIP"
  rm -rf ./META-INF || true
  ;;
zip)
  echo "Unzipping $APEX_SRC"
  unzip -qo "$APEX_SRC"
  rm -rf ./META-INF || true
  ;;
dir)
  if [ "$STAGING_SAME" != true ]; then
    echo "Copying $APEX_SRC to ./apex"
    cp -R "$APEX_SRC" ./apex
  fi
  ;;
esac

if [ ! -f ./apex/apexins.sql ]; then
  echo "Error: ./apex/apexins.sql not found. The source is not an APEX release (the zip must hold a top-level apex folder)." >&2
  exit 1
fi

# The release number of the staged APEX. images/apex_version.txt is part of every
# Oracle APEX zip and reads "Oracle APEX Version:  24.1". For X.Y the check ran
# above already.
if ! [[ "$APEX_SRC" =~ ^[0-9]{2}\.[0-9]+$ ]]; then
  STAGED_VERSION=""
  if [ -f ./apex/images/apex_version.txt ]; then
    STAGED_VERSION=$(grep -oE '[0-9]+\.[0-9]+' ./apex/images/apex_version.txt | head -1 || true)
  fi
  if [ -n "$STAGED_VERSION" ]; then
    echo "APEX version to install: $STAGED_VERSION"
    check_downgrade "$STAGED_VERSION"
  else
    echo "Warning: cannot read the APEX version from ./apex/images/apex_version.txt. Skipping the downgrade check." >&2
  fi
fi

echo "Installing APEX"

cd ./apex || exit 1

sql -name "$DB_CONN_NAME" <<SQL
@apexins.sql TBS_APEX TBS_APEX TEMP /i/
exit;
SQL

cd ..

echo "Configure APEX images"
# APEX install succeeded above -- now it is safe to refresh the served images.
# Clear the target's CONTENTS (not the dir itself) so removed/renamed files from
# an older version don't linger, while keeping the directory inode and its perms
# intact -- it is a live bind-mount source for the ORDS container.
mkdir -p ./apex-images
find ./apex-images -mindepth 1 -delete
cp -R ./apex/images/. ./apex-images/

echo "Configuring INTERNAL workspace settings"

# Session-timeout defaults depend on the hardening flag. A local-only dev DB
# gets very long sessions for convenience; a hardened install (SECURE_MODE=true,
# set by `install.sh --secure`, meant for a hosted test DB) gets bounded ones.
if [ "${SECURE_MODE:-false}" = "true" ]; then
  # Secure: 18h max length, 8h max idle.
  MAX_SESSION_LENGTH_SEC=64800
  MAX_SESSION_IDLE_SEC=28800
else
  # Dev convenience: 7 days for both.
  MAX_SESSION_LENGTH_SEC=604800
  MAX_SESSION_IDLE_SEC=604800
fi

# get workspace settings (extended session timeout, etc)
WS_SETTINGS=$(get_ws_settings "INTERNAL")

# -S hides the SQLcl banner, "feedback off" hides the "PL/SQL procedure
# successfully completed" and "Commit complete" lines. Errors still show.
sql -S -name "$DB_CONN_NAME" <<SQL
  set feedback off

  declare
    l_username varchar2(100) ;
  begin
    $WS_SETTINGS

    select creator
      into l_username
      from PUBLICSYN where SNAME = 'APEX_UTIL'
     fetch first 1 row only;

    -- Instance-level APEX settings via the supported public API instead of
    -- poking wwv_flow_platform_prefs directly.
    apex_instance_admin.set_parameter('MAX_SESSION_IDLE_SEC', $MAX_SESSION_IDLE_SEC);
    apex_instance_admin.set_parameter('MAX_SESSION_LENGTH_SEC', $MAX_SESSION_LENGTH_SEC);
    -- 9999 is the max ACCOUNT_LIFETIME_DAYS the API allows (validated against
    -- [1-9][0-9]{0,3}); ~27 years, i.e. effectively never for a dev env.
    apex_instance_admin.set_parameter('ACCOUNT_LIFETIME_DAYS', 9999);
    apex_instance_admin.set_parameter('MAX_APPLICATION_BACKUPS', 3);
    -- Instance-wide default for a true runtime-cascade parameter: a workspace
    -- with no explicit override resolves this to the instance value at runtime,
    -- so we no longer set it per-workspace in scripts/util/get_ws_settings.sh.
    -- (ALLOW_HOSTING_EXTENSIONS is NOT such a parameter -- it is a NOT NULL
    -- per-workspace column, so it stays in get_ws_settings.sh.)
    apex_instance_admin.set_parameter('MAX_WEBSERVICE_REQUESTS', 100000);

    -- Relax the APEX site-admin password rule so the auto-generated
    -- alphanumeric ORACLE_PASSWORD (used as the INTERNAL ADMIN password by
    -- after-first-db-start.sh) is accepted by apxchpwd. This is a dev-only
    -- environment.
    apex_instance_admin.set_parameter('STRONG_SITE_ADMIN_PASSWORD', 'N');
    commit;

    -- ACL to allow web service requests
    dbms_network_acl_admin.Append_host_ace(
      host => '*',
      ace => Xs\$ace_type(
        privilege_list => Xs\$name_list('connect')
      , principal_name => l_username
      , principal_type => xs_acl.ptype_db
      )
    );

    commit;

  end;
  /

  commit;
SQL

# Remember an explicit choice, so a later install.sh or rebuild installs the same APEX.
if [ -n "$APEX_ARG" ]; then
  set_env_kv APEX_VERSION "$APEX_SRC"
  echo "Saved APEX_VERSION=\"$APEX_SRC\" in .env"
fi

if [ "$FRESH_INSTALL" = true ]; then
  # First APEX install on this database. An upgrade keeps the ADMIN password.
  ./scripts/util/set-apex-admin-password.sh
  # apexins.sql creates APEX_PUBLIC_USER locked. ORDS proxies every APEX request
  # to it, and only the ORDS first-boot install unlocks it. When APEX comes after
  # ORDS (install.sh --apex none, then upgrade-apex), nothing else does, and every
  # page fails with ORA-28000 (HTTP 570). Found by a test on uc-ai.
  sql -S -name "$DB_CONN_NAME" <<'SQL'
set feedback off
alter user apex_public_user account unlock;
exit
SQL
  # The APEX debug purge job needs APEX, so it is created now.
  ./scripts/create-purge-jobs.sh
  if [ "${UC_INSTALLING:-0}" != "1" ]; then
    echo
    echo "APEX is installed. ORDS must be restarted to serve it: ./local-26ai.sh restart"
  fi
fi
