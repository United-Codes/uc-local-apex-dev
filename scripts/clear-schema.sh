#!/usr/bin/env bash
# desc: Drop all objects in a schema, keeping the schema itself (-y skips confirmation)

set -e

source ./scripts/util/load_env.sh
source ./scripts/util/user_in_env.sh
source ./scripts/util/apex-installed.sh

if [ -z "$1" ]; then
  echo "Usage: $0 <schema_name> [-y]"
  exit 1
fi
USERNAME=$1

# Check for -y flag
AUTO_YES=false
if [[ "$2" == "-y" ]]; then
  AUTO_YES=true
fi

USERNAME_UPPER=$(echo "$USERNAME" | tr '[:lower:]' '[:upper:]')
USERNAME_LOWER=$(echo "$USERNAME" | tr '[:upper:]' '[:lower:]')

if [[ $USERNAME_LOWER == "sys" ]]; then
  echo "Cannot drop SYS schema"
  exit 1
fi

user_in_env "$USERNAME"

if [[ "$AUTO_YES" == "true" ]]; then
  echo "Dropping all objects in schema $USERNAME_UPPER (auto-confirmed with -y)..."
  answer="y"
else
  read -r -p "Dropping all objects in schema $USERNAME_UPPER. Do you want to continue? (y/n) " answer
fi

if [[ $answer == "y" ]] || [[ $answer == "Y" ]]; then
  echo "Continuing..."

  USER_DB_CONN_NAME="${DB_CONN_BASE}-${USERNAME_LOWER}"

  # -S hides the SQLcl banner, "feedback off" hides the "PL/SQL procedure
  # successfully completed" lines. The connected user is one line.
  sql -S -name "$USER_DB_CONN_NAME" <<SQL
    set serveroutput on feedback off
    exec sys.dbms_output.put_line('Connected as ' || user);

    @./scripts/sql/drop_all.sql

    exit;
SQL

  echo "Schema $USERNAME_UPPER is now empty."
else
  echo "Stopping..."
fi

if ! apex_installed; then
  echo "APEX is not installed. No APEX applications to drop."
  exit 0
fi

if [[ "$AUTO_YES" == "true" ]]; then
  echo "Dropping APEX applications (auto-confirmed with -y)..."
  answer2="y"
else
  read -r -p "Drop APEX applications? (y/n) " answer2
fi

if [[ $answer2 == "y" ]] || [[ $answer2 == "Y" ]]; then
  sql -S -name "$USER_DB_CONN_NAME" <<SQL
    set serveroutput on size unlimited feedback off

    @./scripts/sql/drop_apex_apps.sql

    exit;
SQL
fi
