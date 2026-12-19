# roles

Роли команды (должностные инструкции) в этом репозитории не хранятся: их источник — репозиторий
https://github.com/community-agent-kit/agents-jobs (файлы лежат в его каталоге `roles/`:
`0-manager.md`, `1-analyst.md`, `2-executor.md`, `3-reviewer.md`, `4-auditor.md`).

Как подключить:

```bash
git clone https://github.com/community-agent-kit/agents-jobs ~/agents-jobs
# в kit.env:
KIT_ROLES_DIR=~/agents-jobs/roles
```

Без `KIT_ROLES_DIR` команды `run` и `probe` не запускаются (`check --static` работает и без ролей).

EN: kit ships no roles of its own. Clone https://github.com/community-agent-kit/agents-jobs and set
`KIT_ROLES_DIR=~/agents-jobs/roles` in `kit.env`; `run` and `probe` require it, `check --static` does not.
