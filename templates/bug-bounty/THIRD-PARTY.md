# Third-party material

## Trail of Bits skills

`.claude/skills/` holds seven plugins from
[trailofbits/skills](https://github.com/trailofbits/skills) at commit `149d7b2`
(2026-11-12): audit-context-building, static-analysis, variant-analysis,
differential-review, insecure-defaults, fp-check and cvss-scoring. Licensed
CC BY-SA 4.0 by Trail of Bits; full text in
`licenses/trailofbits-skills-CC-BY-SA-4.0.txt`.

Changes made here:

- Removed each plugin's `evals/` and `tests/` folders (development only).
- Removed `Bash` from the `allowed-tools` line of seven skill and command
  files, so this project's own permission rules decide which shell commands
  run without asking: `static-analysis` (semgrep, sarif-parsing and codeql
  skills), `differential-review` (skill and command), `insecure-defaults`
  (command) and `fp-check` (skill).

To update: copy the same plugin folders from a newer checkout, drop `evals/`
and `tests/`, and redo the `allowed-tools` edit.

## report-writing skill

`.claude/skills/report-writing/SKILL.md` is adapted from the `report-writing`
skill in [shuvonsec/claude-bug-bounty](https://github.com/shuvonsec/claude-bug-bounty)
at commit `82f4512` (2026-11-12), MIT licensed, copyright 2026 Claude Bug
Bounty Hunter Contributors; full text in `licenses/claude-bug-bounty-MIT.txt`.
Rewritten to match this project: HackerOne-first, CVSS through `cvss-scoring`,
no claims beyond what was demonstrated, and no advice to test more
aggressively.
