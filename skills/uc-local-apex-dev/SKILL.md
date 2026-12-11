---
name: uc-local-apex-dev
description: Work with a local Oracle 26ai Free + APEX + ORDS database created by uc-local-apex-dev. Use when the user has a local-26ai container or the `local-26ai.sh` wrapper, or asks to connect to, query, start, stop, create a schema or workspace, clear a schema, or test-install an APEX app or SQL script on their local APEX dev database.
---

# uc-local-apex-dev: operate the local database

`uc-local-apex-dev` runs Oracle Database 26ai Free, APEX, and ORDS in containers.
It is for local development only. Every task has a command in the `local-26ai.sh`
wrapper. Use the wrapper instead of hand-written `docker` or `sql sys` calls.

Docs: https://www.united-codes.com/products/uc-local-apex-dev/docs/

## Find the project

- The wrapper is `local-26ai.sh` in the repository root. It can be on the `PATH`. If not, use the full path.
- Use the wrapper. The scripts in `./scripts/*.sh` need the repository root as the working directory.
- `local-26ai.sh --help` shows every command. Read it before you guess a command name.
- Configuration and passwords are in `.env` in the repository root. Never print it, never commit it, never copy a password into a file that is tracked.

## Connect and run SQL

`create-user` and the installer save SQLcl connections. Use them. Do not type passwords.

```bash
sql -name local-26ai-sys              # SYS as SYSDBA in FREEPDB1
sql -name local-26ai-<schema>         # a schema, for example local-26ai-movies
sql -S -name local-26ai-movies @script.sql   # -S = silent, good for agents
```

For a pipe, send SQL on stdin and end it with `exit`:

```bash
sql -S -name local-26ai-movies <<'SQL'
set pagesize 100 linesize 200
select table_name from user_tables;
exit
SQL
```

SQLcl exits with 0 even when a statement fails. Put `whenever sqlerror exit failure` at the top of piped SQL, and read the output for `ORA-`, `PLS-`, and `SP2-`.

Other tools: host `localhost`, port `1521` (`DB_HOST_PORT` in `.env`, default `1521` if unset), service `FREEPDB1`.
The saved connection names use `DB_CONN_BASE` (default `local-26ai`). A second instance can use another base.
The password of a schema is `<SCHEMA>_USER_PASSWORD` in `.env`.
APEX is at http://localhost:8181/ords/apex. Log in to workspace `INTERNAL`, user `ADMIN`, password `ORACLE_PASSWORD` from `.env`.
Workspaces that `create-user` makes use user `ADMIN` or the schema name. The password is `Welcome_1`, or `ORACLE_PASSWORD` if `WORKSPACE_USE_INTERNAL_PASSWORD=true` or `SECURE_MODE=true` is set. `create-user` shows the password it used.
In secure mode ORDS uses HTTPS. The ports are `ORDS_HTTP_PORT` (default `8181`) and `ORDS_HTTPS_PORT` (default `8443`).

## Common commands

| Goal | Command |
| ---- | ------- |
| Start or stop | `local-26ai.sh start`, `local-26ai.sh stop`, `local-26ai.sh restart` |
| New schema and APEX workspace | `local-26ai.sh create-user <name>` (`--skip-workspace`, `--compress`) |
| Drop all objects and APEX applications of a schema, keep the schema and workspace | `local-26ai.sh clear-schema <name> -y` |
| Remove a schema, its tablespace and datafile, its APEX workspace, and its `.env` password | `local-26ai.sh drop-user <name> -y` |
| Test an APEX app install in a clean schema | `local-26ai.sh test-app-install <file.sql> -y` |
| Test a SQL script in a clean schema | `local-26ai.sh test-script-install <file.sql> -y` |
| Unlock APEX/ORDS accounts ("Account Is Locked") | `local-26ai.sh unexpire-accounts` |
| Install utPLSQL | `local-26ai.sh install-utplsql` |

`clear-schema` and `drop-user` work only on schemas that have a `<NAME>_USER_PASSWORD` line in `.env` (made by `create-user` or an import). For any other schema, ask the user, then use `sql -name local-26ai-sys`.

Schema names must not contain hyphens. `test-app-install` and `test-script-install`
use the schema `UC_TESTINSTALL_1` and clear it first. Never put real data there.

## Rules for agents

- **Ask before you run a destructive command**: `clear-schema`, `drop-user`, `rebuild`, `import-*`, deleting the `oradata` volume, or `docker compose down -v`. Run `backup-user <name>` or `backup-all` first (see the `uc-local-apex-dev-backup` skill). The `-y` flag skips the confirmation, so use it only after the user agrees.
- Stop the database with `local-26ai.sh stop`, not `docker stop`. The command shuts the database down cleanly.
- The Free edition has hard limits: 2 CPU threads, 2 GB RAM, 12 GB of user data per PDB. If a space or `ORA-12954`/`ORA-01653` problem comes up, use the `uc-local-apex-dev-space` skill.
- Do not edit the `.env` variable names. ORDS reads `.env` too, and some names (`FORCE_SECURE`, `ORDS_DEBUG`) break the ORDS image.
- To change ORDS settings, edit files in `ords-config/`, then restart the ORDS container (`docker compose restart ords-26ai` or `podman compose restart ords-26ai`).
- The database is intentionally unsecure (plain-text passwords, relaxed settings). Do not use it for production data.
- Before you write PL/SQL, check the database version with `select banner_full from v$version;` and the APEX version with `select version_no from apex_release;`.
