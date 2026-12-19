# syntax=docker/dockerfile:1
# check=skip=InvalidDefaultArgInFrom
# Цели: base, tools, agy, opencode, try, egress. Все значения приходят через --build-arg из kit.env.
# Без build-arg под uid/gid: пользователь kit всегда 10001:10001.
ARG BASE_IMAGE

# ---------- base: общий слой ----------
FROM ${BASE_IMAGE} AS base
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git jq bash tar xz-utils \
 && rm -rf /var/lib/apt/lists/*
RUN groupadd -g 10001 kit \
 && useradd -u 10001 -g 10001 -m -d /home/kit -s /bin/bash kit \
 && install -d -o 10001 -g 10001 -m 0700 /home/kit/.kit-login /run/secrets \
 && install -d -o 10001 -g 10001 -m 0755 /work \
 && install -d -o root -g root -m 0755 /home/kit/.local-agent-kit /home/kit/.local-agent-kit/bin
RUN git config --system credential.helper "" \
 && git config --system core.hooksPath /dev/null \
 && git config --system protocol.file.allow never
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    HOME=/home/kit \
    PATH=/home/kit/.local-agent-kit/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
USER 10001:10001
WORKDIR /work

# ---------- tools: инструменты канонических проверок и gitleaks, общий слой для агентов и try ----------
FROM base AS tools
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 make shellcheck \
 && rm -rf /var/lib/apt/lists/*
ARG TARGETARCH
ARG GITLEAKS_VERSION
ARG GITLEAKS_SHA256_ARM64
ARG GITLEAKS_SHA256_AMD64
RUN set -eu; \
    case "${TARGETARCH}" in \
      arm64) a=arm64; sum="${GITLEAKS_SHA256_ARM64}" ;; \
      amd64) a=x64; sum="${GITLEAKS_SHA256_AMD64}" ;; \
      *) echo "gitleaks: архитектура не поддержана: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    mkdir /tmp/gitleaks; cd /tmp/gitleaks; \
    curl -fsSL -o gitleaks.tgz "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_${a}.tar.gz"; \
    echo "${sum}  gitleaks.tgz" | sha256sum -c -; \
    tar --no-same-owner -xzf gitleaks.tgz gitleaks; \
    install -o root -g root -m 0755 gitleaks /usr/local/bin/gitleaks; \
    cd /; rm -rf /tmp/gitleaks
USER 10001:10001

# ---------- node: только для сборки npm-агентов ----------
FROM ${BASE_IMAGE} AS node
ARG TARGETARCH
ARG NODE_VERSION
ARG NODE_SHA256_ARM64
ARG NODE_SHA256_AMD64
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
 && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    case "${TARGETARCH}" in \
      arm64) a=arm64; sum="${NODE_SHA256_ARM64}" ;; \
      amd64) a=x64; sum="${NODE_SHA256_AMD64}" ;; \
      *) echo "архитектура не поддерживается: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${a}.tar.xz"; \
    echo "${sum}  /tmp/node.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/node; tar -xJf /tmp/node.tar.xz -C /opt/node --strip-components=1; \
    rm /tmp/node.tar.xz
ENV PATH=/opt/node/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ---------- opencode-build ----------
FROM node AS opencode-build
WORKDIR /build
COPY locks/opencode/package.json locks/opencode/package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
# Установочный скрипт пакета (кладёт нативный бинарь), запускается явно и без сети.
RUN --network=none cd node_modules/@opencode/cli && node postinstall.mjs

# ---------- agy: Antigravity CLI ----------
FROM tools AS agy
ARG TARGETARCH
ARG AGY_BUILD_ID
ARG AGY_INSTALLER_SHA256
ARG AGY_TGZ_SHA256_ARM64
ARG AGY_TGZ_SHA256_AMD64
ARG AGY_BIN_SHA256_ARM64
ARG AGY_BIN_SHA256_AMD64
USER root
# Установщик скачивается и сверяется с суммой (запись происхождения), но НЕ запускается:
# он ставит только latest и правит профили оболочки.
RUN curl -fsSL -o /tmp/agy-install.sh https://antigravity.google/cli/install.sh \
 && echo "${AGY_INSTALLER_SHA256}  /tmp/agy-install.sh" | sha256sum -c - \
 && rm -f /tmp/agy-install.sh
RUN set -eu; \
    case "${TARGETARCH}" in \
      arm64) dir=linux-arm; file=cli_linux_arm64.tar.gz; tgz="${AGY_TGZ_SHA256_ARM64}"; bin="${AGY_BIN_SHA256_ARM64}" ;; \
      amd64) dir=linux-x64; file=cli_linux_x64.tar.gz; tgz="${AGY_TGZ_SHA256_AMD64}"; bin="${AGY_BIN_SHA256_AMD64}" ;; \
      *) echo "архитектура не поддерживается: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    mkdir /tmp/agy; cd /tmp/agy; \
    curl -fsSL -o agy.tgz "https://storage.googleapis.com/antigravity-public/antigravity-cli/${AGY_BUILD_ID}/${dir}/${file}"; \
    echo "${tgz}  agy.tgz" | sha256sum -c -; \
    tar -xzf agy.tgz antigravity; \
    echo "${bin}  antigravity" | sha256sum -c -; \
    install -o root -g root -m 0755 antigravity /home/kit/.local-agent-kit/bin/agy; \
    cd /; rm -rf /tmp/agy
ENV AGY_CLI_DISABLE_AUTO_UPDATE=1
# Роли, правила, скиллы — симлинки (владелец root) на примонтированные только для чтения /kit/*. Каталоги ~/.gemini*
# 1777 (root, sticky): агент создаёт в них свои файлы, но чужие (root) симлинки удалить или переименовать не может.
RUN install -d -o root -g root -m 1777 /home/kit/.gemini /home/kit/.gemini/config /home/kit/.gemini/antigravity-cli \
 && ln -s /kit/rules/AGENTS.md /home/kit/.gemini/AGENTS.md \
 && ln -s /kit/gen/agy/agents /home/kit/.gemini/config/agents \
 && ln -s /kit/gen/agy/agents /home/kit/.gemini/antigravity-cli/agents \
 && ln -s /kit/skills /home/kit/.gemini/config/skills
USER 10001:10001
# kit-entry — в конце цели (кэш слоёв установки агента не сбрасывается правкой entry.sh)
COPY --chown=root:root --chmod=0755 docker/entry.sh /home/kit/.local-agent-kit/bin/kit-entry
# kit-helper — вызов помощника отдельным процессом agy с моделью роли (только цель agy)
COPY --chown=root:root --chmod=0755 docker/helper.sh /home/kit/.local-agent-kit/bin/kit-helper
# opencode внутри agy: нативный бинарь, обёртка kit-opencode (модель из файла, свой каталог данных, без входа Antigravity), системный конфиг
COPY --from=opencode-build --chown=root:root --chmod=0755 /build/node_modules/@opencode/cli/bin/opencode.exe /home/kit/.local-agent-kit/bin/opencode
COPY --chown=root:root --chmod=0755 docker/opencode-call.sh /home/kit/.local-agent-kit/bin/kit-opencode
ENV OPENCODE_DISABLE_AUTOUPDATE=1 \
    OPENCODE_DISABLE_PROJECT_CONFIG=1 \
    OPENCODE_DISABLE_CLAUDE_CODE=1
USER root
RUN install -d -o root -g root -m 0755 /etc/opencode \
 && ln -s /kit/system/agy/opencode.json /etc/opencode/opencode.json
USER 10001:10001

# ---------- opencode ----------
# В итоговый образ идёт только нативный бинарь (проверено: <агент> --version работает без node).
FROM tools AS opencode
COPY --from=opencode-build --chown=root:root --chmod=0755 /build/node_modules/@opencode/cli/bin/opencode.exe /home/kit/.local-agent-kit/bin/opencode
ENV OPENCODE_DISABLE_AUTOUPDATE=1 \
    OPENCODE_DISABLE_PROJECT_CONFIG=1 \
    OPENCODE_DISABLE_CLAUDE_CODE=1
# Конфиг и шапки opencode — системные пути (симлинки root) на /kit/*, примонтированные только для чтения.
USER root
RUN install -d -o root -g root -m 0755 /etc/opencode \
 && ln -s /kit/system/opencode/config.json /etc/opencode/opencode.json \
 && ln -s /kit/gen/opencode/agents /etc/opencode/agents
USER 10001:10001
COPY --chown=root:root --chmod=0755 docker/entry.sh /home/kit/.local-agent-kit/bin/kit-entry

# ---------- try: проверки проекта, без программ агентов и без входа ----------
FROM tools AS try
USER 10001:10001
COPY --chown=root:root --chmod=0755 docker/entry.sh /home/kit/.local-agent-kit/bin/kit-entry

# ---------- egress: kit-egress ----------
FROM ${BASE_IMAGE} AS egress
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 \
 && rm -rf /var/lib/apt/lists/*
RUN install -d -m 0755 /opt/kit-egress /etc/kit-egress/allow
COPY --chown=root:root --chmod=0644 docker/egress/egress.py docker/egress/test_egress.py /opt/kit-egress/
COPY --chown=root:root --chmod=0644 docker/egress/allow/ /etc/kit-egress/allow/
ENV EGRESS_MODE=enforce \
    EGRESS_LISTEN=0.0.0.0:3128 \
    PYTHONDONTWRITEBYTECODE=1
USER 10001:10001
WORKDIR /opt/kit-egress
CMD ["python3", "/opt/kit-egress/egress.py"]
