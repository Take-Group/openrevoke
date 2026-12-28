#!/bin/sh
# Entry point of the `postgres` image: creates the database cluster in an empty volume, then runs
# the server. The variables and the layout are those of the official postgres image
# (POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB, PGDATA), so its volumes open unchanged.
# The container runs as the postgres user from the start. The image has a shell and PostgreSQL's
# programs, no other commands: builtins only.
set -eu

# Arguments that start with "-" are for the server (the Helm chart passes only those).
case ${1:-} in
    "" | -*) set -- postgres "$@" ;;
esac

if [ "$1" = postgres ] && [ ! -s "$PGDATA/PG_VERSION" ]; then
    if [ -z "${POSTGRES_PASSWORD:-}" ]; then
        echo "The volume is empty and POSTGRES_PASSWORD is not set: cannot create the database." >&2
        exit 1
    fi
    user=${POSTGRES_USER:-postgres}
    database=${POSTGRES_DB:-$user}
    # The name goes into SQL below; without this check the volume would stay without the database.
    case $database in
        *'"'*)
            echo "POSTGRES_DB must not contain a double quote." >&2
            exit 1
            ;;
    esac

    # Connections inside the container need no password, all others do (as in the official image).
    printf '%s\n' "$POSTGRES_PASSWORD" \
        | initdb --username="$user" --pwfile=/dev/stdin --auth=trust --set "listen_addresses=*"
    printf '\nhost all all all scram-sha-256\n' >> "$PGDATA/pg_hba.conf"

    # Single-user mode: nobody can connect before the database exists.
    if [ "$database" != postgres ]; then
        printf 'CREATE DATABASE "%s";\n' "$database" | postgres --single -D "$PGDATA" postgres > /dev/null
    fi
    echo "PostgreSQL is initialized."
fi

exec "$@"
