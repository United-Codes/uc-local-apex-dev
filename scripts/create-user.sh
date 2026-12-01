#!/usr/bin/env bash
# desc: Create a DB schema + APEX workspace with dev grants (--skip-workspace, --compress, --workspace-only, --workspace-name)

set -e

source ./scripts/util/load_env.sh
source ./scripts/util/generate_password.sh
source ./scripts/util/get_ws_settings.sh
source ./scripts/util/user_in_env.sh
source ./scripts/util/user-exists-in-db.sh
source ./scripts/util/apex-installed.sh

skip_workspace=false
compress=false
# --workspace-only: the schema exists already (for example an import made it).
# Create only the APEX workspace and its users. import-all --skip-apex uses it to
# give a schema its empty workspace back, without the apps.
workspace_only=false
WORKSPACE_NAME=""

usage() {
  echo "Usage: $0 <schema_name> [--skip-workspace] [--compress] [--workspace-only] [--workspace-name <name>]"
  echo "  --workspace-only        create only the APEX workspace for an existing schema"
  echo "  --workspace-name <name> name of the workspace (default: the schema name)"
  exit 1
}

# check parameter is passed
if [ -z "$1" ]; then
  usage
fi
USERNAME=$1

# check if username contains hyphen
if [[ "$USERNAME" == *"-"* ]]; then
  echo "Error: Username cannot contain hyphens (-). Oracle identifiers do not support hyphens."
  exit 1
fi
shift # Remove schema_name from argument list

# Process remaining arguments
while [[ $# -gt 0 ]]; do
  case $1 in
  --skip-workspace)
    skip_workspace=true
    shift
    ;;
  --compress)
    compress=true
    shift
    ;;
  --workspace-only)
    workspace_only=true
    shift
    ;;
  --workspace-name)
    if [ -z "${2:-}" ]; then
      echo "Error: --workspace-name needs a name"
      usage
    fi
    WORKSPACE_NAME="$2"
    shift 2
    ;;
  *)
    echo "Error: Unknown parameter '$1'"
    usage
    ;;
  esac
done

USERNAME_UPPER=$(echo "$USERNAME" | tr '[:lower:]' '[:upper:]')
USERNAME_LOWER=$(echo "$USERNAME" | tr '[:upper:]' '[:lower:]')

if [ "$workspace_only" = true ] && [ "$skip_workspace" = true ]; then
  echo "Error: --workspace-only and --skip-workspace exclude each other"
  usage
fi
# A quote in the name would end the string in the PL/SQL below.
WORKSPACE_NAME="${WORKSPACE_NAME:-$USERNAME}"
if [[ "$WORKSPACE_NAME" == *"'"* ]]; then
  echo "Error: the workspace name cannot contain a single quote"
  exit 1
fi

# Decide the APEX workspace login password. By default new workspaces use the
# well-known shared dev password 'Welcome_1'. Set WORKSPACE_USE_INTERNAL_PASSWORD=true
# in .env to instead reuse the (randomly generated) INTERNAL ADMIN password, i.e.
# ORACLE_PASSWORD, which is what the APEX Internal workspace ADMIN also uses.
# A secure install (SECURE_MODE=true, set by `install.sh --secure`) implies this.
if [ "${WORKSPACE_USE_INTERNAL_PASSWORD:-false}" = "true" ] || [ "${SECURE_MODE:-false}" = "true" ]; then
  if [ -z "${ORACLE_PASSWORD:-}" ]; then
    echo "Error: WORKSPACE_USE_INTERNAL_PASSWORD=true but ORACLE_PASSWORD is not set in .env"
    exit 1
  fi
  WS_PASSWORD=$ORACLE_PASSWORD
  WS_PASSWORD_LABEL="the INTERNAL ADMIN password (ORACLE_PASSWORD from .env)"
else
  WS_PASSWORD="Welcome_1"
  WS_PASSWORD_LABEL="Welcome_1"
fi

# When --compress is given, set Advanced Compression defaults on the new
# tablespace so every segment created in it is born compressed (advanced row
# compression for tables, advanced index compression for B-tree indexes). The
# schema is empty at this point, so only the defaults are needed -- no rebuild.
# Use compress-space.sh to apply the same to a schema that already has data.
#
# Both the TABLE and INDEX clauses MUST be set in a single ALTER: each
# ALTER TABLESPACE ... DEFAULT replaces the whole default spec, so a separate
# index-only ALTER would silently reset the table default back to NOCOMPRESS.
COMPRESS_DEFAULTS=""
if [ "$compress" = true ]; then
  COMPRESS_DEFAULTS="
  alter tablespace tbs_${USERNAME_LOWER} default table compress for oltp index compress advanced low;
"
fi

# Ceiling for the new tablespace. The Free edition allows 12 GB of datafiles per
# PDB, and a PDB that goes over the limit will not open again in ANY mode --
# ORA-12954 is raised before the open, so it cannot be repaired from inside.
#
# This is a ceiling, not a reservation. It does not keep the total under 12 GB
# (use `local-26ai.sh used-space` for that). What it guarantees is that one
# runaway schema cannot silently absorb all the remaining headroom: it hits
# ORA-01653 on its own tablespace instead, and every other schema keeps working.
#
# Note that `grant unlimited tablespace` below makes a per-user quota
# unenforceable, so this maxsize is the only working per-schema limit.
USER_TBS_MAXSIZE="${USER_TBS_MAXSIZE:-2G}"

# The script says what it does, step by step; the SQLcl output of each step goes
# to a log instead of the screen. Lines with an error (ORA-, PLS-, SP2-) are
# still shown, and if SQLcl itself fails the whole log is printed.
SQL_LOG=$(mktemp)
trap 'rm -f "$SQL_LOG"' EXIT
quiet_sql() {
  if ! "$@" >"$SQL_LOG" 2>&1; then
    cat "$SQL_LOG"
    return 1
  fi
  grep -E "ORA-|PLS-|SP2-" "$SQL_LOG" || true
}

create_workspace() {
  # get workspace settings (extended session timeout, etc)
  WS_SETTINGS=$(get_ws_settings "$WORKSPACE_NAME")

  echo "Creating APEX workspace ${WORKSPACE_NAME}"
  echo "  - developers ADMIN and ${USERNAME_UPPER}"
  echo "  - no forced password change, no expiry"
  echo "  - hosting extensions allowed"

  quiet_sql sql -name "$DB_CONN_NAME" <<SQL
    select user from dual;

    BEGIN
      apex_instance_admin.add_workspace (
        p_workspace      => '${WORKSPACE_NAME}',
        p_primary_schema => '${USERNAME}'
      );

      commit;

      $WS_SETTINGS

      apex_util.set_workspace( p_workspace => '${WORKSPACE_NAME}');

      commit;

      APEX_UTIL.CREATE_USER(
        p_user_name                    => '${USERNAME}',
        p_web_password                 => '${WS_PASSWORD}',
        p_email_address                => '${USERNAME}@localhost.com',
        p_developer_privs              => 'ADMIN:CREATE:DATA_LOADER:EDIT:HELP:MONITOR:SQL',
        p_change_password_on_first_use => 'N',
        p_default_schema               => '${USERNAME}'
      );

      commit;

      APEX_UTIL.CREATE_USER(
        p_user_name                    => 'ADMIN',
        p_web_password                 => '${WS_PASSWORD}',
        p_email_address                => 'admin@localhost.com',
        p_developer_privs              => 'ADMIN:CREATE:DATA_LOADER:EDIT:HELP:MONITOR:SQL',
        p_change_password_on_first_use => 'N',
        p_default_schema               => '${USERNAME}'
      );

      commit;

      for c1 in (select user_name from apex_workspace_apex_users) loop
        begin
          apex_util.unexpire_workspace_account(p_user_name => c1.user_name);
        exception
          when others then
            null;
        end;
      end loop;

      commit;
    END;
    /

    exit;
SQL

  echo "  - password: ${WS_PASSWORD_LABEL}"
  echo "  - login: http://localhost:${ORDS_HTTP_PORT:-8181}/ords/apex"
}

# --workspace-only stops here: the schema, its grants and its SQLcl connection
# exist already, so only the workspace is missing.
if [ "$workspace_only" = true ]; then
  if ! apex_installed; then
    echo "Error: APEX is not installed. There is no workspace to create."
    exit 1
  fi
  # Two workspaces cannot have the same name. A second run does nothing.
  WS_COUNT=$(sql -S -name "$DB_CONN_NAME" <<SQL 2>/dev/null | grep -Eo '^[[:space:]]*[0-9]+' | head -n1 | tr -d ' '
set heading off feedback off pagesize 0 verify off
select count(*) from apex_workspaces where upper(workspace) = upper('${WORKSPACE_NAME}');
exit
SQL
  )
  if [ "${WS_COUNT:-0}" != "0" ]; then
    echo "APEX workspace ${WORKSPACE_NAME} exists already. Skipping."
    exit 0
  fi
  create_workspace
  exit 0
fi

# if user exists in .env file
if user_in_env_bool "$USERNAME"; then

  if user_exists_in_db "$USERNAME"; then
    echo "User $USERNAME already exists in the database"
    exit 0
  fi

  ENV_VAR=${USERNAME_UPPER}_USER_PASSWORD

  if [ -z "${!ENV_VAR}" ]; then
    echo "Error: User is listed in env but ${ENV_VAR} is empty"
    exit 1
  fi

  USER_PASSWORD=${!ENV_VAR}
else
  # generate password and save to .env file
  USER_PASSWORD=$(generate_password)
  echo "${USERNAME_UPPER}_USER_PASSWORD=\"$USER_PASSWORD\"" >>.env
fi

# Counted from the grant lines below, so the message cannot drift from them.
GRANT_COUNT=$(grep -cE '^[[:space:]]*grant[[:space:]].*[[:space:]]to[[:space:]]+\$\{USERNAME\};' "$0")

echo "Creating schema ${USERNAME_UPPER}"
echo "  - tablespace TBS_${USERNAME_UPPER} (max ${USER_TBS_MAXSIZE})"
if [ "$compress" = true ]; then
  echo "  - Advanced Compression on by default"
fi
echo "  - ${GRANT_COUNT} development grants: tables, views,"
echo "    PL/SQL, jobs, JavaScript, AQ, Data Pump"
echo "  - debugger access"

quiet_sql sql -name "$DB_CONN_NAME" <<SQL
  select user from dual;

  create tablespace tbs_${USERNAME_LOWER}
    datafile 'tbs_${USERNAME_LOWER}.dat'
      size 10M
      reuse
      autoextend on next 2M
      maxsize ${USER_TBS_MAXSIZE};
${COMPRESS_DEFAULTS}
  create user ${USERNAME}
    identified by "${USER_PASSWORD}"
    default tablespace tbs_${USERNAME_LOWER}
  ;

  grant db_developer_role to ${USERNAME};
  grant create session to ${USERNAME};
  grant create table to ${USERNAME};
  grant create view to ${USERNAME};
  grant create any trigger to ${USERNAME};
  grant create any procedure to ${USERNAME};
  grant create sequence to ${USERNAME};
  grant create synonym to ${USERNAME};
  grant unlimited tablespace to ${USERNAME};

  -- also recommended when with apex workspace
  grant create cluster to ${USERNAME};
  grant create dimension to ${USERNAME};
  grant create indextype to ${USERNAME};
  grant create job to ${USERNAME};
  grant create materialized view to ${USERNAME};
  grant create operator to ${USERNAME};
  grant create procedure to ${USERNAME};
  grant create trigger to ${USERNAME};
  grant create type to ${USERNAME};
  grant create any context to ${USERNAME};
  grant create mle to ${USERNAME};
  grant create property graph to ${USERNAME};
  grant create assertion to ${USERNAME};
  grant execute dynamic mle to ${USERNAME};

  grant execute on dbms_crypto to ${USERNAME};
  grant execute on dbms_lock   to ${USERNAME};
  grant execute on dbms_lob    to ${USERNAME};
  grant execute on dbms_xmlgen to ${USERNAME};
  grant execute on dbms_sql    to ${USERNAME};
  grant execute on dbms_random to ${USERNAME};
  grant execute on dbms_aqadm to ${USERNAME};
  grant execute on dbms_aq to ${USERNAME};
  grant execute on javascript to ${USERNAME};
  grant aq_administrator_role to ${USERNAME};
  grant select_catalog_role to ${USERNAME};

  grant debug connect session to ${USERNAME};
  grant debug connect any to ${USERNAME};
  grant debug any procedure to ${USERNAME};

  grant read, write on directory datapump_import_dir to ${USERNAME};
  grant read, write on directory datapump_export_dir to ${USERNAME};


  -- allow debug
  begin
  DBMS_NETWORK_ACL_ADMIN.APPEND_HOST_ACE(
    host => '*',
    ace  =>  xs\$ace_type(privilege_list => xs\$name_list('jdwp'),
                         principal_name => '${USERNAME}',
                         principal_type => xs_acl.ptype_db));
  end;
  /

  exit;
SQL

# Without APEX there is nothing to create a workspace in. Act as if the user
# gave --skip-workspace, so the schema is still created.
if [ "$skip_workspace" != true ] && ! apex_installed; then
  echo "Note: APEX is not installed. Creating the schema without a workspace."
  skip_workspace=true
fi

if [ "$skip_workspace" = true ]; then
  echo "Skipping the APEX workspace (--skip-workspace or no APEX installed)"
else
  create_workspace
fi

USER_DB_CONN_NAME="${DB_CONN_BASE}-${USERNAME_LOWER}"

echo "Enabling ORDS REST for the schema"
echo "Saving SQLcl connection ${USER_DB_CONN_NAME}"

quiet_sql sql "${USERNAME_LOWER}"/"${USER_PASSWORD}"@localhost:"${DB_HOST_PORT:-1521}"/FREEPDB1 <<SQL
  select user from dual;

  conn -save ${USER_DB_CONN_NAME} -savepwd -replace

  begin
    ords.enable_schema;
  end;
  /

  exit;
SQL

echo "Done. Connect with:"
echo "  sql -name $USER_DB_CONN_NAME"
