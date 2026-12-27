# Skill: Backend timezone

## What it does

No zone is baked into the images. Every container gets `TZ` from `.env`, default UTC;
the installer writes the host's zone there. The organization has its own zone, chosen in
the first-run setup, which the panel uses for dates (`skills/frontend/timezone.md`).

## Files involved

- `compose.yaml` (self-hosting) and `compose.dev.yaml` (local dev stack): `TZ: ${TZ:-UTC}` for
  every service, `timezone` and `log_timezone` of PostgreSQL
- `Dockerfile`: `app` and `backend-dev` install `tzdata`, so DST rules are available
- `backend/app/config.py`: `settings.timezone` (from `TZ`), the zone of the seeded organization
- `backend/app/services/timezones.py`: IANA zones an organization can pick

Temporal and database timestamps are unambiguous instants. Business rules and
presentation convert them to the zone they need.

## How to extend

- Pass `TZ: ${TZ:-UTC}` to every new service in both compose files.
- Install `tzdata` in every new minimal or Alpine-based target of the `Dockerfile`.
- Use timezone-aware datetimes. Do not persist naive local datetimes.
