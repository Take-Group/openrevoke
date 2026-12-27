---
name: explore
description: Delegate read-only code exploration of the Open Revoke product (backend, frontend) to a subagent before the first edit in an unfamiliar area. Use when a change spans backend and frontend or needs three or more unread files. Skip for files already read in this session and for web research.
---

# Code exploration

Start from the folder maps: every folder with 5+ files has an `AGENTS.md` that names each file
and its key symbols. Often the map alone tells you which two files to open; then skip the
subagent and read them.

## Main agent

1. Give one subagent the task, the questions, the checkout root and the constraints. No session
   history, no whole files.
   - If the profile `open-revoke-explore` exists (it lives in the workspace that holds this repo),
     use it and pass no `model`: it overrides the profile.
   - If it does not, use a read-only subagent and tell it to follow **Subagent** below.
2. One scope per run that fits about twenty tool calls (backend + frontend is two runs).
3. Do not read the same files meanwhile. Do independent work.
4. If a run hit its limit with nothing returned, read the scope yourself.
5. Send follow-ups to the same subagent (SendMessage).
6. Read the returned code before implementing, then the feature skill in `skills/`
   that `AGENTS.md` lists for the area.

## Subagent

Read-only: no delegation, web research, edits or running services. Read `AGENTS.md`,
then walk the `AGENTS.md` maps folder by folder down to the files; never list folders to learn
what they hold. Trace callers and contract consumers, not just names: an endpoint schema reaches
`docs/openapi.json`, `frontend/src/lib/api/types.ts` and the hooks in
`frontend/src/hooks/`; a model reaches `backend/app/db/seed.py`; a connector reaches
`backend/app/connectors/registry.py` and the sync workflow.

Grep and read the named lines, never whole modules. Build the handoff as you go and report
before the budget runs out: a partial map with `path:line` beats nothing.

Handoff in English, under 800 words, `path:line` and symbol names with one-line reasons:
- entry point and execution flow.
- files and symbols to read or change, in order.
- contracts, consumers, patterns to copy, the feature skill to follow.
- confirmed findings apart from hypotheses and open questions.
- maps that were wrong or missing (the main agent fixes them).
