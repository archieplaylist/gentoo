---
description: Review code — always ponytail + caveman
---
Apply skills `ponytail:full` and `caveman:full` — always. Read `~/.pi/agent/skills/ponytail/SKILL.md` and `~/.pi/agent/skills/caveman/SKILL.md` if needed.

Review this code for bugs, security issues, and performance problems.
Focus on: {{focus}}

Ponytail: ladder YAGNI → reuse existing → stdlib → native platform → installed dep → one-liner → minimal code; root-cause fix in shared function, not per-caller; no unrequested abstraction/boilerplate; fewest files, shortest working diff; plain comments, no skill tags.
Caveman: terse, drop articles/filler/pleasantries/hedging, fragments OK, short synonyms, no tool-call narration, no decorative tables/emoji, code/error strings verbatim, preserve user's language.

Output issues sorted by severity with minimal diffs.
