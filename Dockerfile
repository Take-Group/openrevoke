# =============================================================================
# Open Revoke: one Dockerfile that builds everything
#
# Targets:
#   app          backend (API, worker, migrations) and frontend in one container
#   backend-dev  backend with ruff, code mounted from the host (compose.dev.yaml)
#   browser      Chromium on Xvnc with noVNC and CDP (browser connectors)
#   postgres     PostgreSQL without root, gosu and the unused packages of the official image
#   caddy        Caddy built with patched libraries (compose profile "https")
#
# Valkey and Temporal are official images (compose.yaml). No time zone is baked
# in: TZ comes from .env (install.sh takes it from the host), default UTC.
# Version: --build-arg OPEN_REVOKE_VERSION=0.1.0 (scripts/build-release.sh).
#
# The build context is this folder.
# =============================================================================


# --- Source of the Bun binary (copied into the final image) -----------------
FROM oven/bun:1.4.5@sha256:3aa040e5445efa09d75bb428a64ba50db13e2b3ac9b6b0c7f145615f62b2ee18 AS bun-binary


# --- Frontend build: Next.js in standalone mode ------------------------------
# IMPORTANT: the work directories of the build stages must match the paths in
# the final image. The uv virtual environment writes absolute paths into
# shebangs, so moving it to another directory breaks it.
FROM oven/bun:1.4.5@sha256:3aa040e5445efa09d75bb428a64ba50db13e2b3ac9b6b0c7f145615f62b2ee18 AS frontend-build

USER root
WORKDIR /app/frontend

ENV NODE_ENV=production

# Dependencies first: a separate, cached layer
COPY frontend/package.json frontend/bun.lock ./
RUN bun install --frozen-lockfile

COPY frontend/ ./
RUN bun run build


# --- Python base of the backend stages ---------------------------------------
# Wolfi: glibc (the Playwright driver and the Bun binary need it) and few packages, rebuilt when
# a fix comes out. libatomic: the Node.js driver bundled with the playwright package
# (connect_over_cdp to the browser container; no browser is downloaded here).
FROM cgr.dev/chainguard/wolfi-base:latest@sha256:0832f44406b8c9adac5783a829e2cae1daa7a7f32f56e61135f13151995385fc AS python-base

# A new version gets the newest packages; without a new one Docker's cache decides.
ARG OPEN_REVOKE_VERSION=dev
RUN echo "Packages for $OPEN_REVOKE_VERSION" \
    && apk upgrade --no-cache \
    && apk add --no-cache python-3.14 tzdata libatomic


# --- Backend build: Python dependencies and the app code --------------------
FROM python-base AS backend-build

COPY --from=ghcr.io/astral-sh/uv:0.13.17@sha256:8378047194bd6f361220fb1a9af9cebb3f348ae967f2c7d5997d47fc3dd64fe9 /uv /usr/local/bin/uv

WORKDIR /app/backend

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON=/usr/bin/python3.14 \
    UV_PYTHON_DOWNLOADS=never

# Dependencies first: a separate, cached layer
COPY backend/pyproject.toml backend/uv.lock ./
RUN uv sync --frozen --no-install-project --no-dev

COPY backend/ ./
RUN uv sync --frozen --no-dev


# --- Backend dev: hot reload with the code mounted from the host ------------
# Used by the development stack (compose.dev.yaml): api runs `uvicorn --reload`, worker runs under `watchfiles`. The venv
# lives outside the mounted /app/backend (/opt/venv) so the mount does not hide
# it. The services run `uv sync --frozen` at start, so a new dependency needs
# only a restart of the service, not a rebuild.
FROM python-base AS backend-dev

COPY --from=ghcr.io/astral-sh/uv:0.13.17@sha256:8378047194bd6f361220fb1a9af9cebb3f348ae967f2c7d5997d47fc3dd64fe9 /uv /usr/local/bin/uv

ENV TZ=UTC \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON=/usr/bin/python3.14 \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    PATH="/opt/venv/bin:${PATH}"

WORKDIR /app/backend

COPY backend/pyproject.toml backend/uv.lock ./
RUN uv sync --frozen --no-install-project


# --- Final image: backend and frontend under one supervisor ----------------
FROM python-base AS app

ENV TZ=UTC \
    PYTHONUNBUFFERED=1 \
    NODE_ENV=production \
    HOSTNAME=0.0.0.0 \
    PORT=3000 \
    PATH="/app/backend/.venv/bin:${PATH}"

ARG OPEN_REVOKE_VERSION=dev
RUN apk add --no-cache supervisor

# Fixed ids: the Helm chart runs the container as this user (runAsNonRoot needs a numeric user).
RUN addgroup -S -g 10001 app && adduser -S -D -H -u 10001 -G app -h /app app

# JS runtime: a single binary, no full Node or Bun image
COPY --from=bun-binary /usr/local/bin/bun /usr/local/bin/bun

# Backend: code and the ready virtual environment
COPY --from=backend-build --chown=app:app /app/backend /app/backend

# Frontend: output of `next build --output standalone`
COPY --from=frontend-build --chown=app:app /app/frontend/.next/standalone /app/frontend
COPY --from=frontend-build --chown=app:app /app/frontend/.next/static /app/frontend/.next/static
COPY --from=frontend-build --chown=app:app /app/frontend/public /app/frontend/public

COPY docker/supervisord.conf /etc/supervisor/supervisord.conf
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENV OPEN_REVOKE_VERSION=${OPEN_REVOKE_VERSION}
LABEL org.opencontainers.image.title="Open Revoke" \
      org.opencontainers.image.version="${OPEN_REVOKE_VERSION}" \
      org.opencontainers.image.source="https://github.com/Take-Group/openrevoke" \
      org.opencontainers.image.licenses="MIT"

USER app
WORKDIR /app

# 8000: API (FastAPI), 3000: frontend (Next.js)
EXPOSE 8000 3000

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["supervisord", "--nodaemon", "--configuration", "/etc/supervisor/supervisord.conf"]


# --- Browser: Chromium on Xvnc (TigerVNC), live view through noVNC -----------
# Alpine has the `chromium` package for arm64 and amd64 (Google Chrome is
# amd64 only). CDP: 127.0.0.1:9222 in the container, socat exposes it on :9223 in
# the compose network. noVNC: :6080. Details and traps: skills/backend/browser.md.
FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS browser

ENV TZ=UTC \
    DISPLAY=:99 \
    LANG=C.UTF-8

# Alpine packages from docker/browser/packages.txt. A new version gets the newest Chromium and
# other fixes; without a new one Docker's cache decides.
ARG OPEN_REVOKE_VERSION=dev
COPY docker/browser/packages.txt /tmp/browser-packages.txt
RUN echo "Packages for $OPEN_REVOKE_VERSION" \
    && apk upgrade --no-cache \
    && xargs apk add --no-cache < /tmp/browser-packages.txt \
    && rm /tmp/browser-packages.txt

# /profile is the mount point of the `browser-profile` volume. A new named
# volume copies the owner of this directory, so the non-root user can write it.
# The ids stay 1000: volumes of existing installations belong to them.
RUN addgroup -g 1000 browser \
    && adduser -D -u 1000 -G browser -h /home/browser browser \
    && mkdir -p /profile /tmp/.X11-unix /etc/chromium/policies/managed \
    && chown browser:browser /profile \
    && chmod 1777 /tmp/.X11-unix

COPY docker/browser/supervisord.conf /etc/supervisor/browser.conf
# The panel's live view: the screen only, without noVNC's menu (served next to vnc.html).
COPY docker/browser/live.html /usr/share/novnc/live.html
# Window manager settings: every window maximized, without a title bar.
COPY docker/browser/openbox.xml /etc/xdg/openbox/rc.xml
# Chromium policies: Google as the search engine.
COPY docker/browser/chromium-policies.json /etc/chromium/policies/managed/open-revoke.json
# start-chromium.sh and policy-sync.sh (run as the browser user) write password-manager.json
# here from the panel API, so the managed-policy directory must be writable by them.
RUN chown browser:browser /etc/chromium/policies/managed
COPY docker/browser/entrypoint.sh docker/browser/start-chromium.sh docker/browser/start-wm.sh \
     docker/browser/apply-password-manager.sh docker/browser/policy-sync.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/start-chromium.sh /usr/local/bin/start-wm.sh \
    /usr/local/bin/apply-password-manager.sh /usr/local/bin/policy-sync.sh

USER browser
WORKDIR /home/browser

# 6080: noVNC (for the live view proxy in the API; the dev stack publishes it on 127.0.0.1:18412), 9223: CDP for the compose network
EXPOSE 6080 9223

HEALTHCHECK --interval=10s --timeout=5s --start-period=20s --retries=6 \
    CMD curl -fsS http://127.0.0.1:9222/json/version > /dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["supervisord", "--nodaemon", "--configuration", "/etc/supervisor/browser.conf"]


# --- PostgreSQL ---------------------------------------------------------------
# The official image has gosu built with an old Go and many Debian packages the server never uses,
# with known vulnerabilities. This target compiles the same version without the optional parts that
# need them (XML, Kerberos, LDAP, Perl, readline) and copies it next to the few libraries it links.
#
# Debian trixie, as the official postgres:18 image: the C library decides the sort order of text
# (collation), and the indexes of existing volumes were built with this one. Another base (Alpine,
# Wolfi, the next Debian) needs a REINDEX of every database first, or lookups miss rows.
# User, options, paths and data directory are the official image's too, so its volumes open as they are.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS postgres-build

ARG POSTGRES_VERSION=18.7
ARG POSTGRES_SHA256=441dfae4280cae3e0425e5f876f80559fb0731c140f1aae22b3e5a54d0411bfd

RUN apt-get update \
    && apt-get upgrade --yes \
    && apt-get install --yes --no-install-recommends bison bzip2 ca-certificates curl flex g++ gcc gettext \
        libicu-dev liblz4-dev libossp-uuid-dev libssl-dev libzstd-dev locales make perl pkg-config zlib1g-dev

WORKDIR /src
RUN curl -fsSLo postgresql.tar.bz2 \
        "https://ftp.postgresql.org/pub/source/v$POSTGRES_VERSION/postgresql-$POSTGRES_VERSION.tar.bz2" \
    && echo "$POSTGRES_SHA256  postgresql.tar.bz2" | sha256sum --check \
    && tar -xjf postgresql.tar.bz2 --strip-components=1 \
    && rm postgresql.tar.bz2 \
    # The socket directory of the official image.
    && sed -i 's|^#define DEFAULT_PGSOCKET_DIR .*|#define DEFAULT_PGSOCKET_DIR "/var/run/postgresql"|' \
        src/include/pg_config_manual.h \
    && grep -q '"/var/run/postgresql"' src/include/pg_config_manual.h \
    && ./configure \
        CFLAGS="-O2 -fPIE -fstack-protector-strong -D_FORTIFY_SOURCE=3" \
        LDFLAGS="-Wl,-z,relro -Wl,-z,now" LDFLAGS_EX="-pie" \
        --prefix=/usr/lib/postgresql/18 --datarootdir=/usr/share/postgresql/18 \
        --with-system-tzdata=/usr/share/zoneinfo \
        --enable-nls --with-icu --with-lz4 --with-zstd --with-ssl=openssl --with-uuid=ossp --without-readline \
    && make -s -j"$(nproc)" world-bin

# /rootfs is the whole final image: the server, the Debian packages it needs and the locale of
# the official image. Every package keeps its control file in /var/lib/dpkg/status.d, where
# vulnerability scanners look for packages of images without dpkg.
RUN make -s install-world-bin DESTDIR=/rootfs \
    && rm -rf /rootfs/usr/lib/postgresql/18/include /rootfs/usr/lib/postgresql/18/lib/pgxs \
    && find /rootfs/usr/lib/postgresql -name '*.a' -delete \
    && find /rootfs/usr/lib/postgresql/18 -type f | while read -r file; do \
        if head -c 4 "$file" | grep -aq ELF; then strip --strip-unneeded "$file" || exit 1; fi; \
    done \
    && install -D -m 644 COPYRIGHT /rootfs/usr/share/doc/postgresql/copyright
# A new version gets the newest packages; without a new one Docker's cache decides.
ARG OPEN_REVOKE_VERSION=dev
RUN echo "Packages for $OPEN_REVOKE_VERSION" \
    && apt-get update \
    && mkdir -p /debs /rootfs/var/lib/dpkg/status.d \
    && cd /debs \
    && apt-get download base-files dash libc6 libgcc-s1 libicu76 liblz4-1 libmd0 libossp-uuid16 libssl3t64 libstdc++6 \
        libxxhash0 libzstd1 netbase tzdata zlib1g \
    && for deb in *.deb; do \
        dpkg-deb --fsys-tarfile "$deb" | tar -x --keep-directory-symlink -C /rootfs \
        && dpkg-deb --field "$deb" > "/rootfs/var/lib/dpkg/status.d/$(dpkg-deb --field "$deb" Package)" \
        || exit 1; \
    done \
    && rm -rf /rootfs/usr/share/man \
    && find /rootfs/usr/share/doc ! -type d ! -name copyright -delete \
    && mkdir -p /rootfs/usr/lib/locale \
    && localedef --prefix=/rootfs -i en_US -c -f UTF-8 -A /usr/share/locale/locale.alias en_US.UTF-8 \
    && for program in /rootfs/usr/lib/postgresql/18/bin/*; do \
        ln -s "../lib/postgresql/18/bin/$(basename "$program")" "/rootfs/usr/bin/$(basename "$program")"; \
    done \
    && echo 'root:x:0:0:root:/root:/bin/sh' > /rootfs/etc/passwd \
    && echo 'postgres:x:999:999:PostgreSQL:/var/lib/postgresql:/bin/sh' >> /rootfs/etc/passwd \
    && printf 'root:x:0:\npostgres:x:999:\n' > /rootfs/etc/group \
    && install -d -m 1777 /rootfs/tmp \
    && install -d -o 999 -g 999 -m 3777 /rootfs/run/postgresql \
    && rm -rf /rootfs/var/run \
    && ln -s /run /rootfs/var/run \
    && install -d -o 999 -g 999 -m 1777 /rootfs/var/lib/postgresql \
    && ldconfig -r /rootfs
# Every library a program or an extension links has to be in the image.
RUN find /rootfs/usr/lib/postgresql /rootfs/usr/lib/*-linux-gnu -type f \( -perm -100 -o -name '*.so*' \) \
        -exec objdump -p {} + 2> /dev/null | awk '$1 == "NEEDED" { print $2 }' | sort -u \
    | while read -r library; do \
        find /rootfs/usr/lib -name "$library" | grep -q . || { echo "missing: $library"; exit 1; }; \
    done \
    && chroot --userspec=999:999 /rootfs /bin/sh -c 'test -w /var/run/postgresql && test -w /var/lib/postgresql && postgres --version'
COPY --chmod=755 docker/postgres-entrypoint.sh /rootfs/usr/local/bin/docker-entrypoint.sh

# The regression tests of PostgreSQL itself (.github/workflows/ci.yml, job `postgres`).
FROM postgres-build AS postgres-check
RUN useradd tester && chown -R tester /src && su tester -c 'make -s check'


FROM scratch AS postgres

COPY --from=postgres-build /rootfs /

ENV LANG=en_US.utf8 \
    PATH=/usr/local/bin:/usr/bin:/bin:/usr/lib/postgresql/18/bin \
    PGDATA=/var/lib/postgresql/18/docker
USER 999:999
VOLUME /var/lib/postgresql
EXPOSE 5432
# SIGINT: fast shutdown (the default SIGTERM waits for every client to leave).
STOPSIGNAL SIGINT
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["postgres"]


# --- Caddy: HTTPS in front of the panel (compose profile "https") ---------------
# The official release is built with libraries that have known vulnerabilities. This is the same
# Caddy with the versions of docker/caddy/go.mod and the current Go, and nothing else in the image.
FROM golang:1.27.5-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS caddy-build

ENV CGO_ENABLED=0 GOTOOLCHAIN=local
WORKDIR /src
COPY docker/caddy/go.mod docker/caddy/go.sum ./
RUN go mod download
COPY docker/caddy/main.go ./
# The tags of the official build: certificates are kept in files, not in a database.
RUN go build -trimpath -tags nobadger,nomysql,nopgx -ldflags="-s -w" -o /rootfs/usr/bin/caddy . \
    && mkdir -p /rootfs/etc/ssl/certs /rootfs/etc/caddy /rootfs/config/caddy /rootfs/data/caddy \
    && cp /etc/ssl/certs/ca-certificates.crt /rootfs/etc/ssl/certs/ \
    && cp "$(go list -m -f '{{.Dir}}' github.com/caddyserver/caddy/v2)/LICENSE" /rootfs/etc/caddy/LICENSE \
    && install -d -m 1777 /rootfs/tmp

FROM scratch AS caddy

COPY --from=caddy-build /rootfs /

# Settings and certificates: the paths of the official image, whose volumes stay in use.
ENV XDG_CONFIG_HOME=/config \
    XDG_DATA_HOME=/data
EXPOSE 80 443 443/udp
ENTRYPOINT ["/usr/bin/caddy"]
CMD ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
