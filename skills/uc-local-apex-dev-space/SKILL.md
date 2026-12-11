---
name: uc-local-apex-dev-space
description: Manage disk space on a local uc-local-apex-dev (Oracle 26ai Free) database. Use when the 12 GB limit, `used-space`, ORA-12954, ORA-01653, "database full", a PDB that will not open, shrinking, compressing, or a growing UNDO, SYSAUX or APEX debug table comes up.
---

# uc-local-apex-dev: disk space and the 12 GB limit

Oracle Database Free allows 12 GB of datafiles per PDB. If the PDB goes over the limit,
its next open fails with `ORA-12954`, and no command inside the PDB can free space.
Check the space early.

## Check

```bash
local-26ai.sh used-space              # table per tablespace
local-26ai.sh used-space --summary    # key=value lines
local-26ai.sh used-space --quiet      # exit code only
```

Exit codes: `0` OK, `1` the command failed, `10` WARNING (default 9.5 GB), `11` CRITICAL (default 11 GB).
Change the limits with `SPACE_WARN_GB` and `SPACE_CRIT_GB` in `.env`.

## Free space, cheapest first

1. `local-26ai.sh create-purge-jobs`: purge jobs keep 7 days of APEX debug and Logger data.
2. `local-26ai.sh shrink-space`: purges audit records, rebuilds bloated tables, shrinks datafiles. It asks three questions: purge audit records (default yes), drop old APEX schemas (default no, irreversible), rebuild tables (default yes). `--auto` answers yes, no, yes, so it purges the audit history. It can run for minutes.
3. `local-26ai.sh compress-space <schema> -y`: Advanced Compression on the schema tablespace (Free includes it).
4. `local-26ai.sh drop-user <schema> -y`: removes a schema, its datafile, and its APEX workspace. Ask the user first and back up first.

Run `shrink-space` before the status becomes CRITICAL. Each method needs free room to work in.

## Prevent

- `local-26ai.sh cap-tablespaces --check` lists datafiles with no `MAXSIZE`. `--apply` sets ceilings. Run it once on a database that was created with version 26.3 or older.
- Per-schema tablespaces get a ceiling from `USER_TBS_MAXSIZE` (default `2G`). A schema that hits it gets `ORA-01653` while the rest keep working. Raise `USER_TBS_MAXSIZE` in `.env` for new schemas. A higher ceiling still counts toward the 12 GB, so ask the user before you raise one.
- `create-user <name> --compress` makes new segments compressed from the start.

## If something fails

- `local-26ai.sh stop` exits `11` when the status stays CRITICAL after an automatic shrink. `stop --force` skips the shrink. Free space first if you can.
- `ORA-12954` at open: the PDB is over 12 GB. Follow "The database does not start and the log shows ORA-12954" in the FAQ: https://www.united-codes.com/products/uc-local-apex-dev/docs/other/faq/ . The recovery opens the CDB, switches into the PDB in a restricted way, and takes a datafile offline. Do not delete datafiles or the `oradata` volume. Show the user the steps before you run them.
- The Free limits (2 CPU, 2 GB RAM, 12 GB) are enforced by the database kernel. `INIT_SGA_SIZE` and `INIT_PGA_SIZE` only move memory between pools. They do not raise a limit.
