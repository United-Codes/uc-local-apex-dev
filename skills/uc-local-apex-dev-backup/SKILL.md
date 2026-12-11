---
name: uc-local-apex-dev-backup
description: Back up, restore, import, or rebuild a local uc-local-apex-dev database (DataPump, APEX workspace and app exports, ORDS modules). Use when the user asks to back up or restore schemas, import a DataPump dump or workspace export, move data to a new database image or host, or run `rebuild` or `import-all`.
---

# uc-local-apex-dev: backup, restore, rebuild

The backup commands export schemas with DataPump. They also export APEX workspaces,
applications, and ORDS modules. Files go to `./backups/export`. Files that you want
to import go to `./backups/import`.

## Commands

| Goal | Command |
| ---- | ------- |
| Back up every schema | `local-26ai.sh backup-all` |
| Back up one schema | `local-26ai.sh backup-user <name>` |
| Restore one schema (creates the user if missing). First copy its files from `./backups/export` to `./backups/import` | `local-26ai.sh import-backup <name>` |
| Import a dump from another database | `local-26ai.sh import-datapump <name> [-rs <target>] [-rt <old>=<new>]` |
| Import everything in `./backups/import` | `local-26ai.sh import-all [-y] [-j N]` |
| Show what an export does not carry | `local-26ai.sh export-gaps` |
| Back up, replace the database volume, import again | `local-26ai.sh rebuild [-y] [-j N] [--accept-losses]` |
| Copy dumps between host and container | `local-26ai.sh sync-backups-folder [push\|pull\|both] [schema]` |
| Fix a workspace export that fails to import | `local-26ai.sh fix-ws-group-ids` |

## Workflow

1. Before any risky step (`clear-schema`, `drop-user`, an image change, an upgrade), run `backup-user <name>` or `backup-all`.
2. Check that the files exist in `./backups/export` and are not empty.
3. After a restore, check object counts and invalid objects:

```bash
sql -S -name local-26ai-<name> <<'SQL'
select object_type, count(*) from user_objects group by object_type order by 1;
select object_name, object_type from user_objects where status <> 'VALID';
exit
SQL
```

## Know the gaps

A schema export does not carry everything. `export-gaps` shows the gaps. Typical ones:
`SYS`-owned grants, database links with passwords, scheduler credentials, APEX web
credentials, end-user passwords, and Deep Data Security data grants. `backup-all`
writes `unrecoverable.txt` to `./backups/export/recovery`. `rebuild` exits with code `2`
when the import worked but the user must do the steps in that file. Read it and
tell the user.

## Rules for agents

- `rebuild` deletes the database volume and the contents of `./ords-config`. It also replaces everything in `./backups/import` with a copy of `./backups/export`, so copy out dumps that exist only there. Ask the user, and let the command show its prompt. Use `-y` only after the user agrees.
- `--accept-losses` means the user accepts the losses in `unrecoverable.txt`. With `-y`, `rebuild` stops if that file is not empty. Never add the flag without the user's consent.
- Do not run `test-backup-fixtures` on a database that holds real data. It is for a throw-away test database.
- `import-backup` handles `ORA-20987` (dangling subscriptions) by itself and prints WARNING lines. Read them. See "Applications with a missing master component" in the docs.
- Check free space before you import (`local-26ai.sh used-space`). A dump can push the PDB past 12 GB. See the `uc-local-apex-dev-space` skill.

Docs: https://www.united-codes.com/products/uc-local-apex-dev/docs/getting-started/backups/
