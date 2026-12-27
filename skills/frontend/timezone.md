# Skill: Frontend timezone

## What it does

Formats every date in the organization's time zone (chosen in the
first-run setup, suggested from the computer's zone, changed in
`/settings`), regardless of the viewer's device. Before the auth state
loads, the browser's own zone applies. No zone is baked into the build.

## Files involved

- `frontend/src/lib/date-time.ts` — shared `formatDateTime` formatter,
  `setAppTimeZone` (called by `components/auth/auth-gate.tsx` with
  `organization.timezone`)

## Flow

1. `AuthGate` sets the organization's zone before the panel renders and
   remounts the panel when it changes.
2. `formatDateTime` always passes the explicit timezone to
   `Intl.DateTimeFormat` and uses the `pl-PL` locale.

## How to extend

- Use `formatDateTime` instead of calling `toLocaleString()` directly.
- In the panel use `formatWhen` from `frontend/src/lib/format.ts`: numeric
  `22.11.2026, 18:24` (no Polish month names in the English UI) and `—`
  for null.
- For a live clock based on the current moment, render it after client mount
  to avoid a Next.js hydration mismatch.
- Keep API timestamps unambiguous, preferably ISO 8601 with an explicit
  offset or `Z`.
