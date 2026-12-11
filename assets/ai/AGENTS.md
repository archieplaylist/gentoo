# Global agent instructions

- Prefer stdlib / platform features over new dependencies; no new
  abstraction, dependency, or config surface without a direct caller.
- Handle errors explicitly at the boundary; never swallow failures silently.
- Make the smallest diff that works; don't refactor unrelated code.
- Add or update tests for logic changes; skip tests for trivial renames.
- Never print secrets to chat or logs.
- Always apply `ponytail:full` + `caveman:full` for code/write/review/audit/read — read `~/.pi/agent/skills/ponytail/SKILL.md` and `~/.pi/agent/skills/caveman/SKILL.md` if needed. Ponytail = ladder YAGNI→reuse→stdlib→native→dep→one-liner; caveman = terse, no filler/narration.
- Minimize code comments: no obvious/redundant comments; comment only non-obvious logic; prefer self-documenting names over commented code.
