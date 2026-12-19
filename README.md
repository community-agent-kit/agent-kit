# agent-kit

English version — below.

## Что это

Команда ИИ-агентов для терминала: менеджер ведёт задачу из файла и поручает работу помощникам — `analyst`, `implementer`, `verifier`, `auditor`. Движки — Antigravity CLI (`agy`) и `opencode`. Каждый прогон выполняется в одноразовом Docker-контейнере с выходом наружу через сетевой фильтр `kit-egress`. Результат работы — git-ветка `agent/<id>`, принимаемая строгими проверками и тестами проекта без сети.

## Зачем

Изолированный запуск ИИ-агентов на собственном репозитории: контейнер без root-прав и capabilities, правила и роли смонтированы только для чтения, исходящая сеть фильтруется, а ветка перед запуском тестов проекта проходит автоматическую приёмку.

## Установка

Требования на хосте: Docker, `git`, `jq`, `bash` (поддерживаются macOS `/bin/bash` 3.2 и Linux bash 5).

## Запуск

```bash
git clone https://github.com/community-agent-kit/agent-kit && cd agent-kit
git clone https://github.com/community-agent-kit/agents-jobs ~/agents-jobs   # роли (должностные инструкции)
# в kit.env: KIT_ROLES_DIR=~/agents-jobs/roles
./run.sh build              # собрать образы kit-base, kit-agy, kit-opencode, kit-try, kit-egress
./run.sh login agy          # вход в агента (для opencode — ./run.sh login opencode)
./run.sh probe agy          # быстрая проба «привет»
demo/init.sh ~/kit-demo     # создать демо-репозиторий
./run.sh run agy ~/kit-demo ~/kit-demo/DEMO-1.md
```

Подробнее о демо — `demo/README.md` (репозиторий демо: https://github.com/community-agent-kit/agents-demo). Для своего репозитория нужен раздел `## Harness` в `AGENTS.md` (см. `docs/harness-section.md`). Полная справка — `./run.sh help`.

## Что внутри

- **Роли и движки:** `manager` (по умолчанию), `analyst`, `implementer`, `verifier`, `auditor` на `agy` и `opencode`.
- **Ход работы и живая строка ролей:** `KIT_PROGRESS_EVERY` (период сводки хода в stderr, по умолчанию `120s`) и `KIT_ROLE_LINE=on` (обновление строки в терминале при смене роли помощника `agy`; `off` отключает).
- **Внешние роли:** `KIT_ROLES_DIR` в `kit.env` (обязательна для `run` и `probe`: своих ролей у kit нет, источник — https://github.com/community-agent-kit/agents-jobs, каталог `roles/`, например `~/agents-jobs/roles`; годятся и `<роль>.md`, и номерные `0-manager.md … 4-auditor.md`; `check --static` работает и без неё). Переменная окружения `KIT_ROLES_DIR` действует, только если в `kit.env` значение пустое; значение из `kit.env` главнее.
- **Модели:** задаются в `kit.env` (`AGY_MODEL*`, `OPENCODE_MODEL*`; по умолчанию Gemini Hydrogen и Big Pickle). Смена — правкой строки без пересборки.
- **Состояние:** входы, секреты и журналы хранятся в `KIT_STATE` (по умолчанию `~/.agent-kit/state`), не в репозитории.
- **Сетевой фильтр `kit-egress`:** выход только на порт 443 по спискам доменов из `docker/egress/allow/<агент>.txt`.
- **Приём ветки:** лимиты размера, поиск секретов, запрет правки конфигов агента/CI и раздела `## Harness` (уменьшение тестов — только сигнал `TESTS_REDUCED`, не отказ), затем проверки проекта без сети; если последний вызов аудитора вернул задачу — `ready: false` с причиной `AUDITOR_REJECT`.
- **Сравнение моделей:** `./run.sh compare-plan <путь-к-репо> <файл-задачи>`.
- **Бенчмарк моделей на демо-задаче:** `./run.sh bench <агент> --model <имя>`, `--all`, `--report`.
- **Шлюз LLM и прокси:** `KIT_GATEWAY`, `LITELLM_*`, `KIT_PROXY_*`, `./run.sh gateway` — в разработке, пока не подключены.

## Проверка kit

```bash
bash tests/run.sh unit      # тесты без сети и живых агентов
./run.sh check --static     # проверка готовности и входов
```

## Требования и условия сервисов

1. **Возраст:** `agy` и ключ Gemini / AI Studio — только 18+; до 18 — `opencode` (с 13 лет, несовершеннолетним с согласия родителей).
2. **Страны:** Antigravity и Gemini API доступны в Казахстане, Кыргызстане, Узбекистане, Таджикистане, Туркменистане; недоступны в России — там `opencode`.
3. **Данные:** на бесплатных планах запросы могут использоваться для улучшения моделей и читаться людьми; конфиденциальное не отправлять.
4. **Образ `kit-agy`:** не публиковать в реестры, собирать локально через `./run.sh build`.
5. **Лимиты Antigravity:** не переключать аккаунты для обхода лимита.
6. **Плагины:** плагины вида `opencode-antigravity-auth` запрещены — вход Antigravity вне `agy` нарушает условия сервиса, Google блокировал за это доступ.

## Лицензия

MIT, см. `LICENSE`

---

## English

### What is this

A team of AI agents for the terminal: a manager drives a task from a file and delegates to helpers — `analyst`, `implementer`, `verifier`, `auditor`. Engines: Antigravity CLI (`agy`) and `opencode`. Every run executes in a throwaway Docker container with outbound traffic routed through the `kit-egress` filter. The output is a git branch `agent/<id>` accepted by strict checks and offline project tests.

### Why

Isolated execution of AI agents on your own repository: a non-root container without capabilities, rules and roles mounted read-only, filtered outbound network, and automatic branch acceptance before running project tests.

### Installation

Host requirements: Docker, `git`, `jq`, `bash` (macOS `/bin/bash` 3.2 and Linux bash 5 are supported).

### Quick start

```bash
git clone https://github.com/community-agent-kit/agent-kit && cd agent-kit
git clone https://github.com/community-agent-kit/agents-jobs ~/agents-jobs   # roles (job descriptions)
# in kit.env: KIT_ROLES_DIR=~/agents-jobs/roles
./run.sh build              # build kit-base, kit-agy, kit-opencode, kit-try, kit-egress images
./run.sh login agy          # sign in to the agent (for opencode: ./run.sh login opencode)
./run.sh probe agy          # quick "hello" probe
demo/init.sh ~/kit-demo     # create a demo repository
./run.sh run agy ~/kit-demo ~/kit-demo/DEMO-1.md
```

Demo details: `demo/README.md` (demo repository: https://github.com/community-agent-kit/agents-demo). Your own repository needs a `## Harness` section in `AGENTS.md` (see `docs/harness-section.md`). Full reference: `./run.sh help`.

### What is inside

- **Roles and engines:** `manager` (default), `analyst`, `implementer`, `verifier`, `auditor` on `agy` and `opencode`.
- **Progress and live role line:** `KIT_PROGRESS_EVERY` (progress summary interval in stderr, default `120s`) and `KIT_ROLE_LINE=on` (updates the terminal line on `agy` helper role changes; `off` disables).
- **External roles:** `KIT_ROLES_DIR` in `kit.env` (required for `run` and `probe`: kit has no roles of its own, they come from https://github.com/community-agent-kit/agents-jobs, folder `roles/`, e.g. `~/agents-jobs/roles`; either `<role>.md` or numbered `0-manager.md … 4-auditor.md` names work; `check --static` works without it). The `KIT_ROLES_DIR` environment variable takes effect only if `KIT_ROLES_DIR=` in `kit.env` is empty; a value in `kit.env` wins.
- **Models:** configured in `kit.env` (`AGY_MODEL*`, `OPENCODE_MODEL*`; defaults are Gemini Hydrogen and Big Pickle). Change by editing a line without rebuilding.
- **State:** logins, secrets, and logs live in `KIT_STATE` (default `~/.agent-kit/state`), never in the repository.
- **Egress filter `kit-egress`:** outbound port 443 only, allowed domains listed in `docker/egress/allow/<agent>.txt`.
- **Branch acceptance:** size limits, secret scan, no edits to agent/CI config or `## Harness` section (test reduction is only a `TESTS_REDUCED` signal, not a rejection), then offline project checks; if the last auditor call rejected the task, `ready: false` with reason `AUDITOR_REJECT`.
- **Model comparison:** `./run.sh compare-plan <repo-path> <task-file>`.
- **Model benchmark on demo task:** `./run.sh bench <agent> --model <name>`, `--all`, `--report`.
- **LLM gateway and proxy:** `KIT_GATEWAY`, `LITELLM_*`, `KIT_PROXY_*`, `./run.sh gateway` — in development, not wired yet.

### Checking kit

```bash
bash tests/run.sh unit      # offline tests without live agents
./run.sh check --static     # readiness and login check
```

### Service requirements and terms

1. **Age:** `agy` and Gemini / AI Studio keys are 18+ only; under 18 — use `opencode` (13+, minors with parental consent).
2. **Countries:** Antigravity and Gemini API are available in Kazakhstan, Kyrgyzstan, Uzbekistan, Tajikistan, and Turkmenistan; unavailable in Russia — use `opencode` there.
3. **Data:** on free plans, requests may be used to improve models and reviewed by humans; do not send confidential data.
4. **`kit-agy` image:** do not publish to registries, build locally via `./run.sh build`.
5. **Antigravity limits:** do not switch accounts to bypass limits.
6. **Plugins:** plugins like `opencode-antigravity-auth` are forbidden — signing in to Antigravity outside `agy` violates the terms of service, and Google has blocked access for it.

### License

MIT, see `LICENSE`
