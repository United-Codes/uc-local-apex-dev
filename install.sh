#!/usr/bin/env bash
#
# One-shot installer for uc-local-apex-dev.
#
# Runs setup.sh, pulls the container images, brings the stack up, waits for
# the database to become ready, invokes scripts/after-first-db-start.sh
# non-interactively (so the archive-logs prompt picks its default of
# "disable"), then waits for ORDS to finish its first-boot install and
# configures it. APEX and ORDS install into independent schemas, so both
# installs run in parallel on purpose.
#
# Re-running on an already-installed checkout is safe: setup.sh is skipped
# if .env already has all the keys we need, and the readiness loops return
# immediately when the stack is already up.

set -euo pipefail

CURRENT_STEP="startup"
trap 'echo "::error::install.sh failed during step: $CURRENT_STEP" >&2' ERR

# Remember where the user started, so a relative --apex path resolves against it
# and not against the repository directory that the next line changes into.
export ORIGINAL_PWD="${ORIGINAL_PWD:-$PWD}"
cd "$(dirname "${BASH_SOURCE[0]}")"

# set_env_kv (write a key into .env) and the checks for the --apex value.
# shellcheck source=scripts/util/set-env-kv.sh
source ./scripts/util/set-env-kv.sh
# shellcheck source=scripts/util/resolve-apex-version.sh
source ./scripts/util/resolve-apex-version.sh

# ---------------------------------------------------------------------------
# 0. Parse arguments
# ---------------------------------------------------------------------------
# --secure enables a hardened install suitable for a hosted TEST db (not prod):
# it turns off the ORDS surfaces that are reachable without app authentication
# (Database REST API, SQL Developer Web / Database Actions, and debug-to-screen;
# the MongoDB API is closed by not publishing its port) and makes new workspaces
# use the random INTERNAL password instead of the shared 'Welcome_1'. It records
# this as SECURE_MODE=true in .env (NOT FORCE_SECURE, which the Oracle ORDS image
# reads itself). It does NOT touch network/port exposure -- front the stack with
# your own firewall + TLS reverse proxy.
SECURE=false

# --apex chooses the APEX to install. It is saved as APEX_VERSION in .env, so a
# later run of install.sh (for example from rebuild.sh) installs the same APEX.
# Without --apex, .env stays as it is and a missing key means "latest".
APEX_OPT=""

# --name and --port-offset go to setup.sh, which writes them into .env. They set
# the identity of an install (containers, volume, ports), so they are only valid
# while .env does not exist.
NAME_OPT=""
PORT_OFFSET_OPT=""

usage() {
  echo "Usage: $0 [--secure] [--apex <value>] [--name <name>] [--port-offset <n>]"
  echo
  echo "  --secure       Harden the install for a hosted test DB (disables ORDS admin"
  echo "                 surfaces, uses the random INTERNAL password for workspaces)."
  echo "  --apex <value> The APEX to install: latest (default), a version like 24.2,"
  echo "                 a .zip file, a folder with an unzipped APEX, or none."
  echo "  --name <name>  Name this instance, so it can run beside another checkout."
  echo "                 Only for a first install (no .env yet)."
  echo "  --port-offset <n>  Add n (0-1000) to the host ports 1521, 8181 and 8443."
  echo "                 Only for a first install (no .env yet)."
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
  --secure)
    SECURE=true
    shift
    ;;
  --apex)
    [ -n "${2:-}" ] || { echo "Error: --apex needs a value" >&2; usage; }
    APEX_OPT=$(absolutize_apex_value "$2")
    validate_apex_value "$APEX_OPT" || exit 1
    shift 2
    ;;
  --name)
    [ -n "${2:-}" ] || { echo "Error: --name needs a value" >&2; usage; }
    NAME_OPT="$2"
    shift 2
    ;;
  --port-offset)
    [ -n "${2:-}" ] || { echo "Error: --port-offset needs a value" >&2; usage; }
    PORT_OFFSET_OPT="$2"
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

banner() {
  CURRENT_STEP="$1"
  echo
  echo "=== $1 ==="
}

fail_resumable() {
  echo "ERROR: $1" >&2
  echo >&2
  echo "You can safely re-run ./install.sh — it picks up where it left off." >&2
  exit 1
}

# ---------------------------------------------------------------------------
# 1. Preflight checks
# ---------------------------------------------------------------------------
banner "Preflight checks"

# OS-aware "how to install the Compose plugin" guidance (compose_install_hint).
# shellcheck source=scripts/util/compose-hint.sh
source "$(dirname "${BASH_SOURCE[0]}")/scripts/util/compose-hint.sh"

MISSING=()
COMPOSE_ENGINE_FOR_HINT=""

for cmd in sql unzip; do
  if ! command -v "$cmd" &>/dev/null; then
    MISSING+=("$cmd")
  fi
done

if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
  MISSING+=("curl or wget")
fi

# Detect container engine (honor a pre-set CONTAINER_CLI, else prefer docker, fall back to podman).
if [ -n "${CONTAINER_CLI:-}" ]; then
  :
elif command -v docker &>/dev/null; then
  CONTAINER_CLI="docker"
elif command -v podman &>/dev/null; then
  CONTAINER_CLI="podman"
else
  CONTAINER_CLI=""
  MISSING+=("docker or podman")
fi

# Detect its compose command. ONLY the native '<engine> compose' subcommand is
# supported -- the standalone 'docker-compose' / 'podman-compose' tools are not.
if [ -z "$CONTAINER_CLI" ]; then
  :
elif $CONTAINER_CLI compose version &>/dev/null 2>&1; then
  DOCKER_COMPOSE="$CONTAINER_CLI compose"
else
  MISSING+=("$CONTAINER_CLI compose plugin")
  COMPOSE_ENGINE_FOR_HINT="$CONTAINER_CLI"
fi

if [ ${#MISSING[@]} -gt 0 ]; then
  echo "ERROR: required tools are missing:" >&2
  for cmd in "${MISSING[@]}"; do
    echo "  - $cmd" >&2
  done
  # The engine is present but its Compose plugin is not -- explain how to get it.
  if [ -n "$COMPOSE_ENGINE_FOR_HINT" ]; then
    echo >&2
    compose_install_hint "$COMPOSE_ENGINE_FOR_HINT"
  fi
  exit 1
fi

echo "Using container engine: $CONTAINER_CLI"
echo "Using compose command: $DOCKER_COMPOSE"
echo "SQLcl version:"
sql -V || true

# ---------------------------------------------------------------------------
# 2. .env handling
# ---------------------------------------------------------------------------
banner "Prepare .env"

REQUIRED_ENV_KEYS=(
  ORACLE_PASSWORD
  ORACLE_PWD
  DB_CONN_BASE
  DB_CONN_NAME
  CONTAINER_NAME
  DBSERVICENAME
  DBHOST
  DBPORT
  SECURE_MODE
)

if [ -f .env ] && { [ -n "$NAME_OPT" ] || [ -n "$PORT_OFFSET_OPT" ]; }; then
  existing_name=$(sed -n 's/^CONTAINER_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' .env | tail -1)
  echo "ERROR: this checkout is already set up as ${existing_name:-local-26ai}; the name and ports are in .env." >&2
  echo "--name and --port-offset only work on a first install. Edit .env by hand, or use a new checkout." >&2
  exit 1
fi

if [ -f .env ]; then
  echo ".env already exists — validating required keys."
  missing_keys=()
  for key in "${REQUIRED_ENV_KEYS[@]}"; do
    if ! grep -qE "^${key}=" .env; then
      missing_keys+=("$key")
    fi
  done
  if [ ${#missing_keys[@]} -gt 0 ]; then
    echo "ERROR: .env is missing required keys:" >&2
    for key in "${missing_keys[@]}"; do
      echo "  - $key" >&2
    done
    echo "Remove or fix .env and re-run ./install.sh" >&2
    exit 1
  fi
  echo ".env looks good — reusing existing passwords."
else
  echo "No .env found — running setup.sh."
  setup_args=()
  [ -n "$NAME_OPT" ] && setup_args+=(--name "$NAME_OPT")
  [ -n "$PORT_OFFSET_OPT" ] && setup_args+=(--port-offset "$PORT_OFFSET_OPT")
  ./setup.sh ${setup_args[@]+"${setup_args[@]}"}
fi

# When --secure is given, persist it into .env as SECURE_MODE=true so that both
# this install and later `create-user` runs pick up the hardened behavior. We use
# our own key name (NOT the Oracle ORDS image's FORCE_SECURE, which the image
# entrypoint would read from this shared env_file and then refuse to boot without
# TLS certs). We also turn DEBUG_TO_SCREEN off so debug-to-screen stays disabled
# across restarts. Both keys always exist (setup.sh seeds them, SECURE_MODE is
# validated above), so we update in place rather than append duplicates.
if [ "$SECURE" = true ]; then
  echo "Secure mode: setting SECURE_MODE=\"true\" and DEBUG_TO_SCREEN=\"false\" in .env"
  set_env_kv SECURE_MODE true
  set_env_kv DEBUG_TO_SCREEN false
fi

# Persist --apex into .env (APEX_VERSION). The key is optional: .env files from
# before this option have none, and the scripts read that as "latest".
if [ -n "$APEX_OPT" ]; then
  echo "Setting APEX_VERSION=\"$APEX_OPT\" in .env"
  set_env_kv APEX_VERSION "$APEX_OPT"
fi

# Pull in $ORACLE_PASSWORD, the sql() TTY wrapper, and (again) $DOCKER_COMPOSE.
# load_env.sh re-detects compose, which is fine — same result.
# shellcheck disable=SC1091
source ./scripts/util/load_env.sh

# ---------------------------------------------------------------------------
# 2b. Collision guard
# ---------------------------------------------------------------------------
# A second checkout with the default names would take over the containers and
# the database volume of the first one. Compose labels each container with the
# directory it was started from (working_dir), so compare that with this
# checkout. The project name is no good for this: before 26.5 it came from the
# folder name, so an older install of THIS checkout carries a different one.
# A volume has no working_dir label, so check the containers that use it.
# A missing container or volume is fine: it means the name is free.
HERE_LOGICAL=$(pwd)
HERE_PHYSICAL=$(pwd -P)
foreign_owner() { # foreign_owner CONTAINER -> prints its working_dir if it is another checkout
  local wd
  wd=$($CONTAINER_CLI inspect -f '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$1" 2>/dev/null || true)
  if [ -n "$wd" ] && [ "$wd" != "$HERE_LOGICAL" ] && [ "$wd" != "$HERE_PHYSICAL" ]; then
    printf '%s\n' "$wd"
  fi
}
vol="${DB_VOLUME_NAME:-oradata-26ai}"
candidates=("${CONTAINER_NAME:-local-26ai}" "${CONTAINER_NAME:-local-26ai}-ords")
while IFS= read -r c; do
  [ -n "$c" ] && candidates+=("$c")
done < <($CONTAINER_CLI ps -a --filter "volume=$vol" --format '{{.Names}}' 2>/dev/null || true)
for cname in "${candidates[@]}"; do
  other=$(foreign_owner "$cname")
  if [ -n "$other" ]; then
    echo "ERROR: the container '$cname' (name or volume '$vol') belongs to the checkout in $other." >&2
    echo "Another checkout uses this name. Start this checkout with a different name:" >&2
    echo "  delete .env, then run ./install.sh --name <name> --port-offset <n>" >&2
    exit 1
  fi
done

# ---------------------------------------------------------------------------
# 3. Pull images
# ---------------------------------------------------------------------------
banner "Pull container images"
if ! $DOCKER_COMPOSE pull; then
  echo "" >&2
  echo "Image pull failed. If the error says 'unauthorized', a stale login for" >&2
  echo "container-registry.oracle.com is the likely cause. Run this command and try again:" >&2
  echo "  $CONTAINER_CLI logout container-registry.oracle.com" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 4. Start the stack
# ---------------------------------------------------------------------------
banner "Start the stack"
# These bind-mount sources are gitignored (empty on a fresh checkout). Create
# them up front so the bind mounts attach cleanly on every engine — Docker used
# to auto-create them, but with explicit bind options (selinux relabel) that
# implicit behaviour is no longer guaranteed. chmod 777 unconditionally (not just
# on fresh create): under rootless podman the ORDS container's mapped user must be
# able to write /etc/ords/config, and setup.sh's chmod is skipped when .env
# already exists — so ensure the perms here, independent of setup.sh.
mkdir -p ords-config apex-images
chmod 777 ords-config apex-images
# Start ONLY the database here, not the whole stack.
#
# ords-26ai has `depends_on: 26ai: condition: service_healthy`, so a plain
# `up -d` makes compose wait for the database health status before it starts
# ORDS. On rootless podman that wait can never end: from podman 5.5 or so the
# health status never leaves "starting" over the Docker-compatible API socket
# that `podman compose` talks to. It never reports unhealthy either, so compose
# has no failure to report and simply waits. podman 4.9.3 reported Healthy after
# 12 seconds; 5.8.4 reports nothing, which hung this script for 90 minutes on
# "Container local-26ai Waiting" -- before the readiness loop below ever ran.
#
# So do the waiting here instead. Step 5 reads the "DATABASE IS READY TO USE"
# banner out of the log, which works the same on every engine and every version.
# The remaining services start after it, with --no-deps, so no health gate is
# consulted. docker behaves exactly as before, and docker-compose.yml keeps its
# depends_on for anyone who runs `local-26ai.sh start` by hand.
$DOCKER_COMPOSE up -d 26ai

# ---------------------------------------------------------------------------
# 5. Wait for the database to be ready
# ---------------------------------------------------------------------------
banner "Wait for database to be ready (up to 25 minutes)"
wait_start=$SECONDS
deadline=$((SECONDS + 1500))
progress_at=$((SECONDS + 60))
db_ready=false
while (( SECONDS < deadline )); do
  # Capture the logs first, then match against the variable -- do NOT pipe
  # straight into `grep -q`. Under `set -o pipefail`, grep closes the pipe on
  # its first match (SIGPIPE to the writer) and `podman compose logs` can also
  # exit non-zero on its own, either of which makes the *pipeline* non-zero even
  # when the banner matched -- so the `if` never fired and the podman leg looped
  # until timeout despite the DB being ready. docker's compose logs exits clean,
  # which is why only podman hung. The capture + case match avoids the pipe.
  db_log=$($DOCKER_COMPOSE logs 26ai 2>&1 || true)
  case "$db_log" in
  *"DATABASE IS READY TO USE"*)
    echo "Database is ready."
    db_ready=true
    break
    ;;
  esac
  if (( SECONDS >= progress_at )); then
    echo "Still waiting for the database first boot... ($(( (SECONDS - wait_start) / 60 ))/25 min)"
    progress_at=$((SECONDS + 60))
  fi
  sleep 10
done

if [ "$db_ready" != true ]; then
  printf '%s\n' "$db_log" | tail -100 >&2 || true
  fail_resumable "database did not become ready within 25 minutes"
fi

# Now start the rest of the stack. --no-deps keeps compose from evaluating the
# service_healthy condition on 26ai (see the note at step 4) -- the database is
# provably ready at this point, so the gate has nothing left to protect.
banner "Start the remaining services"
$DOCKER_COMPOSE up -d --no-deps ords-26ai

# ---------------------------------------------------------------------------
# 6. Verify the host can reach the database via SQLcl
# ---------------------------------------------------------------------------
# Fail fast (with the real SQLcl error) when the host-side connection is
# broken -- e.g. a defunct Java/SQLcl setup or something else answering on
# the database port. Without this check such problems would only surface as a silent
# timeout in the ORDS wait below. The short retry window covers the listener
# service-registration race right after the DB-ready banner.
banner "Verify host database connection"
deadline=$((SECONDS + 120))
db_conn_ok=false
while (( SECONDS < deadline )); do
  conn_out=$(sql -S "sys/${ORACLE_PASSWORD}@localhost:${DB_HOST_PORT:-1521}/FREEPDB1" as SYSDBA <<'SQL' 2>&1 || true
set heading off feedback off pagesize 0
select 1 from dual;
exit
SQL
  )
  # SQLcl on Java 24+ can prepend JVM noise on stderr -- either a
  # "Picked up JAVA_TOOL_OPTIONS: ..." line (env var set) or a multi-line
  # "WARNING: restricted method ..." block (env var not set) -- and the 2>&1
  # above folds it into conn_out. Match a standalone "1" line rather than
  # squishing the whole blob, so leading noise no longer defeats the check.
  if printf '%s\n' "$conn_out" | grep -qxE '[[:space:]]*1[[:space:]]*'; then
    echo "Host database connection works."
    db_conn_ok=true
    break
  fi
  sleep 10
done

if [ "$db_conn_ok" != true ]; then
  echo "Last SQLcl output:" >&2
  printf '%s\n' "$conn_out" >&2
  fail_resumable "cannot connect to the database from this host (sys@localhost:${DB_HOST_PORT:-1521}/FREEPDB1).
Check that SQLcl ('sql') and its Java runtime work and that nothing else occupies port ${DB_HOST_PORT:-1521}."
fi

# ---------------------------------------------------------------------------
# 7. Run after-first-db-start.sh non-interactively
# ---------------------------------------------------------------------------
# Runs BEFORE the ORDS wait on purpose: it only needs the database (creates
# tablespaces, downloads + installs APEX, sets the ADMIN password), while the
# ORDS container is still busy with its own first-boot install. The two touch
# independent schemas (APEX_* vs ORDS_METADATA/ORDS_PUBLIC_USER), so running
# them in parallel absorbs slow machines where ORDS alone used to blow the
# 15-minute budget.
banner "Run after-first-db-start.sh (installs APEX, applies space optimizations)"
# upgrade-apex.sh runs inside after-first-db-start.sh. ORDS is restarted by this
# script (step 10), so the hint to restart it is not needed.
export UC_INSTALLING=1

# sql_count QUERY — run a one-row count query as SYS and print the number.
sql_count() {
  sql -S "sys/${ORACLE_PASSWORD}@localhost:${DB_HOST_PORT:-1521}/FREEPDB1" as SYSDBA <<SQL 2>/dev/null | grep -oE '[0-9]+' | head -1 || true
set heading off feedback off pagesize 0
$1
exit
SQL
}

# Idempotency: after-first-db-start.sh creates tablespaces, which is not
# re-runnable -- on an already-installed DB it fails hard (and a previous version
# wiped apex-images mid-run). The AUDIT_TRAIL tablespace is the first thing that
# script creates, and it exists whatever APEX the user chose, so its presence is
# a reliable "already ran" signal. The APEX schema is no good for this: it never
# appears with APEX_VERSION=none.
audit_tbs=$(sql_count "select count(*) from dba_tablespaces where tablespace_name = 'AUDIT_TRAIL';")
if [ -n "$audit_tbs" ] && [ "$audit_tbs" -gt 0 ] 2>/dev/null; then
  echo "after-first-db-start.sh already ran — skipping it."
else
  # Closing stdin makes the archive-logs prompt take its default (Y, disable).
  # The APEX ADMIN password is no longer prompted — it reuses ORACLE_PASSWORD.
  ./scripts/after-first-db-start.sh </dev/null
fi

# Resume an APEX install that failed, for example during the download: the
# step above is skipped on the re-run, so install APEX here. The versioned APEX
# schema (e.g. APEX_260100) exists only after apexins.sql has run, so its
# absence means APEX is missing. With APEX_VERSION=none that is intended.
if [ "${APEX_VERSION:-latest}" = "none" ]; then
  echo "APEX_VERSION=none: no APEX is installed."
else
  apex_schemas=$(sql_count "select count(*) from dba_users where regexp_like(username, '^APEX_[0-9]+\$');")
  if [ -n "$apex_schemas" ] && [ "$apex_schemas" -gt 0 ] 2>/dev/null; then
    echo "APEX is already installed — skipping the APEX install."
  else
    ./scripts/upgrade-apex.sh
  fi
fi

# ---------------------------------------------------------------------------
# 7b. Raise open_cursors for large APEX imports
# ---------------------------------------------------------------------------
# The Free image gives FREEPDB1 open_cursors=300, which is a handful of cursors
# below what the SQLcl APEXlang importer needs for a mid-size application. The
# result is an `apex import` that fails at random with ORA-01000, and the error
# names the application instead of the setting. See the script header for the
# measurements.
#
# This runs on EVERY install, not only a fresh one: step 7 is skipped once APEX
# exists, and an installation made before this step still carries the old 300.
# The script raises the value only when the current value is lower, so a re-run
# and a hand-raised ceiling both stay untouched. The change is immediate, so it
# needs no restart. It must stay after step 7, which saves the SYS connection
# that the script uses.
banner "Raise open_cursors for APEX imports"
./scripts/set-open-cursors.sh

# ---------------------------------------------------------------------------
# 8. Wait for ORDS to finish its first-boot install
# ---------------------------------------------------------------------------
banner "Wait for ORDS to be ready (up to 15 minutes)"
ords_query() {
  sql -S "sys/${ORACLE_PASSWORD}@localhost:${DB_HOST_PORT:-1521}/FREEPDB1" as SYSDBA <<'SQL'
set heading off feedback off pagesize 0
select count(*) from dba_synonyms
 where owner = 'PUBLIC' and synonym_name = 'ORDS';
exit
SQL
}
wait_start=$SECONDS
deadline=$((SECONDS + 900))
progress_at=$((SECONDS + 60))
ords_ready=false
while (( SECONDS < deadline )); do
  count=$(ords_query 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)
  if [ "$count" = "1" ]; then
    echo "ORDS is ready."
    ords_ready=true
    break
  fi
  # A dead ORDS container will never finish installing -- fail fast instead
  # of burning the whole timeout.
  running=$($CONTAINER_CLI inspect -f '{{.State.Running}}' "${CONTAINER_NAME:-local-26ai}-ords" 2>/dev/null || true)
  if [ "$running" != "true" ]; then
    $DOCKER_COMPOSE logs ords-26ai 2>/dev/null | tail -200 >&2 || true
    fail_resumable "the ORDS container (${CONTAINER_NAME:-local-26ai}-ords) is not running"
  fi
  if (( SECONDS >= progress_at )); then
    echo "Still waiting for the ORDS first-boot install... ($(( (SECONDS - wait_start) / 60 ))/15 min)"
    progress_at=$((SECONDS + 60))
  fi
  sleep 10
done

if [ "$ords_ready" != true ]; then
  echo "Last readiness check output:" >&2
  check_out=$(ords_query 2>&1 || true)
  printf '%s\n' "$check_out" >&2
  $DOCKER_COMPOSE logs ords-26ai 2>/dev/null | tail -200 >&2 || true
  fail_resumable "ORDS did not finish installing within 15 minutes"
fi

# ---------------------------------------------------------------------------
# 9. Configure ORDS pl/sql gateway mode = proxied
# ---------------------------------------------------------------------------
# `proxied` is the default in ORDS 26.x but older images (and explicit configs)
# may pick `direct`. Setting it explicitly keeps the APEX URL working with
# workspace-level proxy auth in all cases. The command is idempotent. It must
# stay after the ORDS wait so the first-boot installer cannot overwrite it.
banner "Configure ORDS plsql.gateway.mode = proxied"
$CONTAINER_CLI exec "${CONTAINER_NAME:-local-26ai}-ords" bash -c \
  "ords --config /etc/ords/config config --db-pool default set plsql.gateway.mode proxied"

# ---------------------------------------------------------------------------
# 9b. (secure) Disable ORDS surfaces reachable without app authentication
# ---------------------------------------------------------------------------
# Only in --secure mode: turn off the ORDS admin/management surfaces that are
# otherwise exposed on a hosted instance. The APEX runtime + gateway keep
# working; only these extra surfaces are removed. Applied via the same
# `ords config` CLI as the gateway step so it lands in the mounted config, and
# the restart below makes it take effect. Idempotent.
#
# Only settings that PERSIST are set here. Notably absent:
#   - mongo.enabled: the ORDS image entrypoint runs `ords config set mongo.enabled
#     true` on every boot, so setting it false is cosmetic. The MongoDB API is
#     closed instead by NOT publishing its port (27017 is not in docker-compose).
#   - debug.printDebugToScreen: driven by the DEBUG env var (DEBUG_TO_SCREEN in
#     .env, set to false above in secure mode), which the image re-applies every
#     boot.
if [ "$SECURE" = true ]; then
  banner "Secure mode: disable ORDS Database API, SQL Developer Web / Database Actions"
  $CONTAINER_CLI exec "${CONTAINER_NAME:-local-26ai}-ords" bash -c '
    set -e
    ords --config /etc/ords/config config set database.api.enabled false
    ords --config /etc/ords/config config --db-pool default set feature.sdw false
  '
fi

# ---------------------------------------------------------------------------
# 10. Restart ORDS so it picks up APEX + the config change
# ---------------------------------------------------------------------------
banner "Restart ORDS to pick up APEX module"
$DOCKER_COMPOSE restart ords-26ai
# Wait for ORDS to come back so callers (and CI) can immediately use it.
deadline=$((SECONDS + 180))
while (( SECONDS < deadline )); do
  # Capture then match (no pipe into grep) for the same pipefail reason as the
  # DB wait above: a non-zero curl/exec while ORDS is still restarting must not
  # be masked into a false positive, nor a SIGPIPE into a false negative.
  http=$($CONTAINER_CLI exec "${CONTAINER_NAME:-local-26ai}-ords" bash -c \
    "curl -fsS -o /dev/null -w '%{http_code}' http://localhost:8080/ords/" 2>/dev/null || true)
  case "$http" in
  200 | 30[0-9])
    echo "ORDS is back."
    break
    ;;
  esac
  sleep 5
done

# ---------------------------------------------------------------------------
# 11. Final summary
# ---------------------------------------------------------------------------
banner "Done"
if [ "${APEX_VERSION:-latest}" = "none" ]; then
  cat <<EOF
The stack is up. APEX is not installed (APEX_VERSION=none).

  SYS connection: sql -name "\$DB_CONN_NAME"   (after sourcing scripts/util/load_env.sh)

Install APEX later:

  ./local-26ai.sh upgrade-apex --apex <version>

Next: create a schema for your app:

  ./local-26ai.sh create-user <NAME>

EOF
else
  cat <<EOF
The stack is up and APEX is installed.

  APEX:           https://localhost:${ORDS_HTTP_PORT:-8181}/ords/
  APEX workspace: INTERNAL / ADMIN / (your ORACLE_PASSWORD from .env)
  SYS connection: sql -name "\$DB_CONN_NAME"   (after sourcing scripts/util/load_env.sh)

Next: create a workspace + schema for your app:

  ./local-26ai.sh create-user <NAME>

EOF
fi

if [ "$SECURE" = true ]; then
  cat <<'EOF'
Secure mode (SECURE_MODE=true) is enabled:
  - ORDS Database REST API and SQL Developer Web / Database Actions are DISABLED.
  - Debug-to-screen is off (DEBUG_TO_SCREEN=false in .env).
  - The MongoDB API is closed because its port (27017) is not published.
  - New workspaces (create-user) use the random ORACLE_PASSWORD, not 'Welcome_1'.

This does NOT restrict network/port exposure and does NOT rotate the plaintext
secrets in .env / ords-secrets/conn_string.txt. Before hosting: put the stack
behind a firewall + TLS reverse proxy.

EOF
fi
