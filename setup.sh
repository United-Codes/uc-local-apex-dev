#!/bin/bash
PRINT_RED='\033[0;31m'
PRINT_RESET='\033[0m'

source ./scripts/util/generate_password.sh

usage() {
  echo "Usage: $0 [--name <name>] [--port-offset <n>]"
  echo
  echo "  --name <name>      Name this instance (a-z, 0-9, -; starts with a letter; 30 characters"
  echo "                     at most). It sets the compose project, container, volume and the"
  echo "                     SQLcl connection names, so a second checkout does not clash."
  echo "  --port-offset <n>  Add n (0-1000) to the host ports 1521, 8181 and 8443."
  echo
  echo "Without options, setup.sh writes the default names and ports."
  exit 1
}

INSTANCE_NAME=""
PORT_OFFSET=""
while [[ $# -gt 0 ]]; do
  case $1 in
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
  -h | --help)
    usage
    ;;
  *)
    echo "Error: Unknown parameter '$1'" >&2
    usage
    ;;
  esac
done

# The name ends up in container, volume and SQLcl connection names, so keep it
# to lowercase letters, digits and dashes. The 30 character limit keeps the
# derived names (for example "<name>-ords") well inside the engine limits.
if [ -n "$INSTANCE_NAME" ] && ! [[ "$INSTANCE_NAME" =~ ^[a-z][a-z0-9-]{0,29}$ ]]; then
  echo "Error: invalid --name '$INSTANCE_NAME'. Use a-z, 0-9 and -, start with a letter, 30 characters at most." >&2
  exit 1
fi
# 10# forces base 10, so a value like 010 is not read as octal.
if [ -n "$PORT_OFFSET" ]; then
  if ! [[ "$PORT_OFFSET" =~ ^[0-9]{1,4}$ ]] || [ $((10#$PORT_OFFSET)) -gt 1000 ]; then
    echo "Error: invalid --port-offset '$PORT_OFFSET'. Use an integer from 0 to 1000." >&2
    exit 1
  fi
  PORT_OFFSET=$((10#$PORT_OFFSET))
fi

# Name and ports are the identity of an install: its volume holds the data. Do
# not change them on an existing .env, that would orphan the volume.
if [ -f .env ] && { [ -n "$INSTANCE_NAME" ] || [ -n "$PORT_OFFSET" ]; }; then
  echo "Error: .env exists, so --name and --port-offset are not allowed." >&2
  echo "Changing them would orphan the database volume of this install." >&2
  echo "Use a fresh checkout for a new instance." >&2
  exit 1
fi

# generate sys password
SYS_PASSWORD=$(generate_password)

# if .env exsits, rename to .env.bak
if [ -f .env ]; then
  mv .env .env.bak
fi

# Defaults, same as the fallbacks in docker-compose.yml. --name overrides them.
CONN_BASE="local-26ai"
CONN_NAME="local-26ai-sys"
CONTAINER="local-26ai"
if [ -n "$INSTANCE_NAME" ]; then
  CONN_BASE="$INSTANCE_NAME"
  CONN_NAME="${INSTANCE_NAME}-sys"
  CONTAINER="$INSTANCE_NAME"
fi

# port_in_use PORT — true when something listens on localhost:PORT already.
port_in_use() {
  if command -v nc &>/dev/null; then
    nc -z -w 1 localhost "$1" &>/dev/null
  else
    (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
  fi
}

# write .env file with passwords
echo "ORACLE_PASSWORD=\"$SYS_PASSWORD\"" >.env
echo "ORACLE_PWD=\"$SYS_PASSWORD\"" >>.env
#echo "APP_USER=\"$APP_USER\"" >>.env
#echo "APP_USER_PASSWORD=\"$APP_USER_PASSWORD\"" >>.env
echo "DB_CONN_BASE=$CONN_BASE" >>.env
echo "DB_CONN_NAME=$CONN_NAME" >>.env
echo "CONTAINER_NAME=$CONTAINER" >>.env
echo "DBSERVICENAME=\"FREEPDB1\"" >>.env
echo "DBHOST=\"26ai\"" >>.env
echo "DBPORT=\"1521\"" >>.env
# SECURE_MODE is this project's own hardening flag (see install.sh --secure).
# Deliberately NOT named FORCE_SECURE: the Oracle ORDS image reads FORCE_SECURE
# from this shared env_file and would refuse to boot without TLS certs.
echo "SECURE_MODE=\"false\"" >>.env
# ORDS debug-to-screen (maps to the container's DEBUG env in docker-compose.yml).
# Default on for dev; install.sh --secure flips it to false. NOT named ORDS_DEBUG:
# that is a reserved variable inside the ORDS image's `ords` launcher (it holds
# JVM -agentlib:jdwp options) and setting it here breaks the ORDS install.
echo "DEBUG_TO_SCREEN=\"true\"" >>.env

# Instance keys. They are written only when asked for, so a plain setup.sh gives
# the same .env as before and docker-compose.yml uses its defaults.
if [ -n "$INSTANCE_NAME" ]; then
  echo "COMPOSE_PROJECT_NAME=$INSTANCE_NAME" >>.env
  echo "DB_VOLUME_NAME=oradata-$INSTANCE_NAME" >>.env
fi
if [ -n "$PORT_OFFSET" ]; then
  echo "DB_HOST_PORT=$((1521 + PORT_OFFSET))" >>.env
  echo "ORDS_HTTP_PORT=$((8181 + PORT_OFFSET))" >>.env
  echo "ORDS_HTTPS_PORT=$((8443 + PORT_OFFSET))" >>.env
fi

echo "Created .env file"

# Warnings only: a busy port is not fatal here, but the stack cannot start on it.
if [ -n "$INSTANCE_NAME" ] && [ -z "$PORT_OFFSET" ]; then
  echo "Warning: --name without --port-offset keeps the default ports (1521, 8181, 8443)." >&2
  echo "         Two running instances need different ports. Add --port-offset <n>." >&2
fi
DB_PORT_NEW=$((1521 + ${PORT_OFFSET:-0}))
HTTP_PORT_NEW=$((8181 + ${PORT_OFFSET:-0}))
HTTPS_PORT_NEW=$((8443 + ${PORT_OFFSET:-0}))
for pair in "DB_HOST_PORT:$DB_PORT_NEW" "ORDS_HTTP_PORT:$HTTP_PORT_NEW" "ORDS_HTTPS_PORT:$HTTPS_PORT_NEW"; do
  if port_in_use "${pair#*:}"; then
    echo "Warning: port ${pair#*:} is already in use on localhost. Change ${pair%%:*} in .env or use --port-offset." >&2
  fi
done

# create bind-mount dirs if not exists. chmod 777 so the ORDS container's mapped
# user can write them under rootless podman.
if [ ! -d ./ords-config ]; then
  mkdir ./ords-config
  chmod 777 ./ords-config
fi
if [ ! -d ./apex-images ]; then
  mkdir ./apex-images
  chmod 777 ./apex-images
fi

mkdir -p ./backups/export
mkdir -p ./backups/import
