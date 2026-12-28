#!/bin/sh
# Does the `postgres` image of this repository read the volumes of the official image, and the
# official image the volumes of this one? Text is the risk: another C library sorts it in another
# order, and an index built with the old order then misses rows. amcheck finds that.
#
#   scripts/test-postgres-image.sh <image> [official image]
#
# Uses its own containers and volumes (or-pgtest-*) and removes them.
set -eu

IMAGE=${1:?usage: scripts/test-postgres-image.sh <image> [official image]}
OFFICIAL=${2:-postgres:18.7}
NAME="or-pgtest-$$"

cleanup() {
    docker rm -f "$NAME" > /dev/null 2>&1 || true
    docker volume rm "$NAME-old" "$NAME-new" > /dev/null 2>&1 || true
}
trap cleanup EXIT
die() {
    echo "Error: $*" >&2
    docker logs --tail 40 "$NAME" >&2 || true
    exit 1
}
sql() { docker exec -i "$NAME" psql -XqAt -v ON_ERROR_STOP=1 -U postgres -d open_revoke "$@"; }

# start <image> <volume> [docker options]
start() {
    image=$1
    volume=$2
    shift 2
    docker run -d --name "$NAME" --security-opt no-new-privileges "$@" -v "$volume:/var/lib/postgresql" \
        -e POSTGRES_PASSWORD=test -e POSTGRES_DB=open_revoke "$image" > /dev/null
    tries=0
    # Over TCP: the official image answers on the socket while it still creates the database.
    until docker exec "$NAME" pg_isready -q -h 127.0.0.1 -U postgres -d open_revoke 2> /dev/null; do
        tries=$((tries + 1))
        [ "$tries" -lt 60 ] && [ "$(docker inspect -f "{{.State.Running}}" "$NAME")" = true ] \
            || die "$image does not start on the volume $volume"
        sleep 1
    done
}
stop() {
    docker stop -t 60 "$NAME" > /dev/null
    docker logs "$NAME" 2>&1 | grep -q 'database system is shut down' || die "no clean shutdown"
    docker rm "$NAME" > /dev/null
}
ours() { start "$IMAGE" "$1" --cap-drop ALL; }

fill() {
    sql << 'SQL'
CREATE EXTENSION amcheck;
CREATE EXTENSION btree_gin;
CREATE EXTENSION "uuid-ossp";
CREATE TABLE people (id bigserial PRIMARY KEY, name text NOT NULL UNIQUE, data jsonb, note text);
INSERT INTO people (name, data, note)
SELECT (ARRAY['Łukasz','lukasz','Zoë','zoe','Åse','ase','O''Neil','ONeil','o-neil','de la Cruz','_x','ß','SS','日本','Ünal'])[1 + n % 15]
       || (ARRAY['', ' ', '-', '.', '@', '_'])[1 + n % 6] || md5(n::text), jsonb_build_object('n', n), repeat(md5(n::text), 100)
FROM generate_series(1, 20000) AS n;
CREATE INDEX people_lower ON people (lower(name));
CREATE INDEX people_data ON people USING gin (data);
SQL
}
# The same rows in the same order, valid indexes, no other collation version than the recorded one.
check() {
    [ "$(sql -c "SELECT count(*) FROM pg_database WHERE datcollversion <> pg_database_collation_actual_version(oid)")" = 0 ] \
        || die "$1: the collation version differs from the one the volume was made with"
    sql -c "SELECT bt_index_check(i.indexrelid, true) FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
        JOIN pg_am a ON a.oid = c.relam WHERE a.amname = 'btree' AND i.indisvalid" > /dev/null || die "$1: a broken index"
    sql -c "SELECT count(*), md5(string_agg(name || note, '|' ORDER BY name)) FROM people WHERE id <= 20000"
}
write() { sql -c "INSERT INTO people (name) SELECT 'Żółć $1 ' || n FROM generate_series(1, 500) AS n"; }

docker volume create "$NAME-old" > /dev/null
docker volume create "$NAME-new" > /dev/null

echo "==> A volume of $OFFICIAL"
start "$OFFICIAL" "$NAME-old"
fill
before=$(check "$OFFICIAL")
stop

echo "==> The same volume in $IMAGE"
ours "$NAME-old"
[ "$(check "$IMAGE")" = "$before" ] || die "other rows or another order"
write ours
stop

echo "==> And in $OFFICIAL again"
start "$OFFICIAL" "$NAME-old"
[ "$(check "$OFFICIAL")" = "$before" ] || die "other rows or another order after the way back"
[ "$(sql -c "SELECT count(*) FROM people WHERE name LIKE 'Żółć ours %'")" = 500 ] || die "rows written by $IMAGE are missing"
stop

echo "==> An empty volume in $IMAGE, restarted, then in $OFFICIAL"
ours "$NAME-new"
code=0
docker exec -e PGPASSWORD=wrong "$NAME" psql -h "$(docker inspect -f '{{.Config.Hostname}}' "$NAME")" \
    -U postgres -d open_revoke -c 'SELECT 1' > /dev/null 2>&1 || code=$?
[ "$code" != 0 ] || die "a wrong password is accepted from outside"
fill
[ "$(check "$IMAGE")" = "$before" ] || die "a fresh database sorts in another order than $OFFICIAL"
stop
ours "$NAME-new"
[ "$(check "$IMAGE")" = "$before" ] || die "other rows after a restart"
docker exec "$NAME" pg_dump -U postgres -Fc open_revoke > /dev/null || die "pg_dump failed"
stop
start "$OFFICIAL" "$NAME-new"
[ "$(check "$OFFICIAL")" = "$before" ] || die "$OFFICIAL reads the fresh volume in another way"
stop
echo "Volumes open in both images: same rows, same order, valid indexes."
