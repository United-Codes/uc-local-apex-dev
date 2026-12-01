#!/usr/bin/env bash
# desc: Create a second instance in a new folder and install it (--name, --port-offset, --apex, --clone, -y)

# Usage: new-instance.sh <target_dir> --name <name> --port-offset <n> [--apex <value>] [--clone] [-y]
#   <target_dir>        new folder for the checkout. It must not exist or must be empty.
#                       A relative path is resolved against the folder you started in.
#   --name <name>       name of the new instance (container, volume, SQLcl connection names)
#   --port-offset <n>   add n (0-1000) to the host ports 1521, 8181 and 8443
#   --apex <value>      APEX for the new instance: latest, X.Y, a .zip, a folder, or none
#   --clone             also copy the data of this instance (backup-all here, then
#                       import-all --from here --skip-apex there). Needs this stack running.
#                       The new instance gets the schemas, the data and the ORDS modules,
#                       but no APEX apps.
#   -y                  do not ask for confirmation
#
# Test-only: NEW_INSTANCE_SKIP_INSTALL=1 stops after the checkout is created. It does not
# run install.sh and does not clone data. The scripts tests use it.

set -e

# Remember where the user started, so a relative <target_dir> and a relative --apex path
# resolve against it. Then work from the repository root, like the other scripts.
ORIGINAL_PWD="${ORIGINAL_PWD:-$PWD}"
export ORIGINAL_PWD
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$(pwd -P)"

# shellcheck source=scripts/util/validate-instance.sh
source ./scripts/util/validate-instance.sh
# shellcheck source=scripts/util/resolve-apex-version.sh
source ./scripts/util/resolve-apex-version.sh

usage() {
  echo "Usage: $0 <target_dir> --name <name> --port-offset <n> [--apex <value>] [--clone] [-y]"
  echo
  echo "  <target_dir>       New folder for the checkout. It must not exist or must be empty."
  echo "  --name <name>      Name of the new instance (a-z, 0-9, -; starts with a letter)."
  echo "  --port-offset <n>  Add n (0-1000) to the host ports 1521, 8181 and 8443."
  echo "  --apex <value>     The APEX to install: latest (default), a version like 24.2,"
  echo "                     a .zip file, a folder with an unzipped APEX, or none."
  echo "  --clone            Copy the data of this instance (no APEX apps). This stack must run."
  echo "  -y                 Do not ask for confirmation."
  exit 1
}

TARGET_ARG=""
INSTANCE_NAME=""
PORT_OFFSET=""
APEX_OPT=""
CLONE=false
ASSUME_YES=false
while [ $# -gt 0 ]; do
  case "$1" in
  --name)
    [ -n "${2:-}" ] || { echo "Error: --name needs a value" >&2; usage; }
    INSTANCE_NAME="$2"
    shift 2
    ;;
  --port-offset)
    [ -n "${2:-}" ] || { echo "Error: --port-offset needs a value" >&2; usage; }
    PORT_OFFSET="$2"
    shift 2
    ;;
  --apex)
    [ -n "${2:-}" ] || { echo "Error: --apex needs a value" >&2; usage; }
    APEX_OPT="$2"
    shift 2
    ;;
  --clone)
    CLONE=true
    shift
    ;;
  -y | --yes)
    ASSUME_YES=true
    shift
    ;;
  -h | --help)
    usage
    ;;
  -*)
    echo "Error: Unknown parameter '$1'" >&2
    usage
    ;;
  *)
    [ -z "$TARGET_ARG" ] || { echo "Error: more than one target directory given" >&2; usage; }
    TARGET_ARG="$1"
    shift
    ;;
  esac
done

[ -n "$TARGET_ARG" ] || { echo "Error: <target_dir> is required" >&2; usage; }
[ -n "$INSTANCE_NAME" ] || { echo "Error: --name is required" >&2; usage; }
[ -n "$PORT_OFFSET" ] || { echo "Error: --port-offset is required" >&2; usage; }
validate_instance_name "$INSTANCE_NAME" || exit 1
validate_port_offset "$PORT_OFFSET" || exit 1

if [ -n "$APEX_OPT" ]; then
  APEX_OPT=$(absolutize_apex_value "$APEX_OPT")
  validate_apex_value "$APEX_OPT" || exit 1
fi

# The new name must differ from the name of this instance, or both would use the
# same container and volume names. A missing .env means the defaults.
OWN_NAME="local-26ai"
if [ -f .env ]; then
  env_name=$(grep -m1 '^CONTAINER_NAME=' .env | cut -d= -f2- | tr -d "\"'" || true)
  [ -n "$env_name" ] && OWN_NAME="$env_name"
fi
if [ "$INSTANCE_NAME" = "$OWN_NAME" ]; then
  echo "Error: --name '$INSTANCE_NAME' is the name of this instance. Use another name." >&2
  exit 1
fi

# Resolve the target. The parent must exist, so a typo does not create a deep path.
case "$TARGET_ARG" in
/*) TARGET="$TARGET_ARG" ;;
*) TARGET="$ORIGINAL_PWD/$TARGET_ARG" ;;
esac
TARGET="${TARGET%/}"
TARGET_PARENT="$(dirname "$TARGET")"
if [ ! -d "$TARGET_PARENT" ]; then
  echo "Error: the parent directory $TARGET_PARENT does not exist." >&2
  exit 1
fi
TARGET="$(cd "$TARGET_PARENT" && pwd -P)/$(basename "$TARGET")"

if [ -e "$TARGET" ]; then
  if [ ! -d "$TARGET" ] || [ -n "$(ls -A "$TARGET")" ]; then
    echo "Error: $TARGET exists and is not an empty directory." >&2
    exit 1
  fi
fi
# A checkout inside this one would be picked up by this checkout's git and tools.
case "$TARGET/" in
"$ROOT"/*)
  echo "Error: $TARGET is inside this checkout ($ROOT). Choose a folder outside it." >&2
  exit 1
  ;;
esac

DB_PORT=$((1521 + PORT_OFFSET))
HTTP_PORT=$((8181 + PORT_OFFSET))
HTTPS_PORT=$((8443 + PORT_OFFSET))

# --clone runs backup-all here, so this stack must be up. Check it now, before
# anything is created, and not after the new install took ten minutes.
if [ "$CLONE" = true ] && [ "${NEW_INSTANCE_SKIP_INSTALL:-}" != "1" ]; then
  # load_env.sh reads .env and finds the container engine (CONTAINER_CLI). It
  # exports every key of THIS .env, so run it in a subshell: otherwise install.sh
  # and import-all in the new checkout inherit them, and a key that the new .env
  # does not set (APEX_VERSION, schema passwords) would come from this instance.
  # shellcheck disable=SC2016
  running=$(bash -c 'source ./scripts/util/load_env.sh >/dev/null
    $CONTAINER_CLI inspect -f "{{.State.Running}}" "${CONTAINER_NAME:-local-26ai}" 2>/dev/null' || true)
  own_container=$(grep -m1 '^CONTAINER_NAME=' .env 2>/dev/null | cut -d= -f2- | tr -d "\"'" || true)
  own_container="${own_container:-local-26ai}"
  if [ "$running" != "true" ]; then
    echo "Error: --clone needs this instance running, but container $own_container is not." >&2
    echo "Run ./local-26ai.sh start first." >&2
    exit 1
  fi
fi

echo "New instance"
echo "  Target directory: $TARGET"
echo "  Name:             $INSTANCE_NAME"
echo "  Ports:            DB $DB_PORT, HTTP $HTTP_PORT, HTTPS $HTTPS_PORT"
echo "  APEX:             ${APEX_OPT:-latest}"
if [ "$CLONE" = true ]; then
  echo "  Clone data:       yes (schemas, data and ORDS modules of this instance, no APEX apps)"
else
  echo "  Clone data:       no"
fi
echo "  Memory:           each instance needs about 2 GB for the database plus the ORDS JVM."
echo "                    Both instances together need about twice that."

if [ "$ASSUME_YES" != true ]; then
  if [ ! -t 0 ]; then
    echo "Error: no terminal to ask for confirmation. Run again with -y." >&2
    exit 1
  fi
  read -r -p "Continue? [y/N] " answer
  case "$answer" in
  y | Y | yes | YES) ;;
  *)
    echo "Aborted."
    exit 1
    ;;
  esac
fi

# --- Create the checkout -----------------------------------------------------

# Uncommitted changes here are not part of the new checkout.
create_checkout_git() {
  local branch origin_url
  branch=$(git symbolic-ref --short -q HEAD || true)
  if [ -z "$branch" ]; then
    echo "Error: this checkout has a detached HEAD. Check out a branch first." >&2
    return 1
  fi
  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    echo "Warning: this checkout has uncommitted changes to tracked files. The new checkout does not get them." >&2
  fi
  # Cloning the path also works when this checkout is a linked worktree.
  git clone --branch "$branch" "$ROOT" "$TARGET"
  # The clone's origin is this folder. Point it at the real remote, so that
  # "git pull" in the new checkout talks to the same server as this one.
  if origin_url=$(git remote get-url origin 2>/dev/null); then
    git -C "$TARGET" remote set-url origin "$origin_url"
  else
    echo "Note: this checkout has no origin. In the new checkout, origin is this folder."
  fi
}

# A plain copy has no .git. Copy it without the runtime data of this instance:
# it would bring the passwords, the database files and the backups along. The list
# is filtered at the top level only, so a docs folder that has a "backups" page stays.
create_checkout_copy() {
  local entry name entries=()
  for entry in .[!.]* ..?* *; do
    [ -e "$entry" ] || continue
    name="${entry#./}"
    case "$name" in
    .env | .env.bak | ords-config | ords-secrets | apex-images | apex | backups | oradata* | ssl | tools | .dblinter | archive | *.log) continue ;;
    esac
    entries+=("$name")
  done
  mkdir -p "$TARGET"
  tar -cf - --exclude='*.log' -- "${entries[@]}" | tar -xf - -C "$TARGET"
}

# A plain copy can sit inside some other git repository. Only a repository that has
# its root here counts, so such a copy does not clone that other repository.
if [ "$(git rev-parse --show-toplevel 2>/dev/null || true)" = "$ROOT" ]; then
  echo "Creating the checkout with git clone"
  create_checkout_git
else
  echo "Creating the checkout by copying this folder (no git repository)"
  create_checkout_copy
fi

if [ "${NEW_INSTANCE_SKIP_INSTALL:-}" = "1" ]; then
  echo "NEW_INSTANCE_SKIP_INSTALL=1: checkout created, install skipped."
  exit 0
fi

# --- Install -----------------------------------------------------------------

# CONTAINER_CLI stays in the environment, so the new install uses the same engine.
install_args=(--name "$INSTANCE_NAME" --port-offset "$PORT_OFFSET")
[ -n "$APEX_OPT" ] && install_args+=(--apex "$APEX_OPT")

echo
echo "Running install.sh in $TARGET"
rc=0
(cd "$TARGET" && ./install.sh "${install_args[@]}") || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "Error: install.sh failed with exit code $rc." >&2
  echo "The checkout is in $TARGET. Fix the cause, then run ./install.sh there." >&2
  exit "$rc"
fi

# --- Clone the data ----------------------------------------------------------

if [ "$CLONE" = true ]; then
  echo
  echo "Backing up this instance"
  ./scripts/backup-all.sh

  echo
  echo "Importing into $INSTANCE_NAME"
  rc=0
  (cd "$TARGET" && ./local-26ai.sh import-all --from "$ROOT" --skip-apex -y) || rc=$?
  if [ "$rc" -ne 0 ]; then
    # Report the code as it is. The instance runs, only the data is not complete.
    echo "Error: import-all failed with exit code $rc. The instance $INSTANCE_NAME is installed." >&2
    echo "Read the output above. To try again: cd $TARGET && ./local-26ai.sh import-all --from $ROOT --skip-apex -y" >&2
    exit "$rc"
  fi
fi

echo
echo "Instance $INSTANCE_NAME is ready."
echo "  APEX:    https://localhost:$HTTP_PORT/ords/"
echo "  Manage:  cd $TARGET && ./local-26ai.sh <command>"
echo "  SQLcl:   connection ${INSTANCE_NAME}-sys"
