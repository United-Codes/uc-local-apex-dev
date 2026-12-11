# Agent skills for uc-local-apex-dev

Skills that help coding agents work with a local `uc-local-apex-dev` database.

| Skill | Use |
| ----- | --- |
| `uc-local-apex-dev` | Connect, run SQL, create schemas, test installs, safety rules |
| `uc-local-apex-dev-space` | The 12 GB limit, `used-space`, shrink, compress, `ORA-12954` |
| `uc-local-apex-dev-backup` | Backup, restore, import, rebuild |

Install them with the `skills` CLI:

```bash
npx skills add United-Codes/uc-local-apex-dev
```

Or copy the folders to `.claude/skills/` (Claude Code) or `.agents/skills/`.
