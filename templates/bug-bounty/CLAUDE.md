# Bug bounty project

Before any testing, read `program.md` and `scope.txt`. If either is still the
blank template, stop and ask for the program's rules and scope.

- **Scope.** Test only hosts `scope.txt` puts in scope. A hook
  (`.claude/hooks/scope-guard`) blocks Burp and ZAP calls and testing-tool
  targets (URLs, hosts, IP ranges) aimed anywhere else, and any command,
  fetch or browser call aimed at a `!` entry. It cannot see targets read from
  a file or stdin (`httpx -l hosts.txt`, `subfinder ... | nuclei`) or held
  in a script's source, so filter those lists against `scope.txt` yourself
  first. A block is an answer: never rephrase a command to get past it.
- **Rate.** Stay under the rate limit in `program.md` and pass it to every tool
  (`-rl`, `-rate`, `-t`). If `program.md` gives none, ask.
- **Accounts.** Use only the test accounts in `program.md`, created with the
  email alias the program requires.
- **Found credentials.** Never use them. Run `trufflehog` with
  `--no-verification`, since verification logs in with what it finds.
- **Findings.** Keep them in `findings/`. Use the `validate-finding` skill
  before calling anything confirmed, and `report-writing` to draft the report.
  The user submits reports; never submit one or contact the program.
- **Source code.** For a target's code, start with `audit-context-building`,
  then `static-analysis`; once something real turns up, `variant-analysis`
  looks for the same bug elsewhere. `codeql database create` can run the
  target's build scripts, so ask before running it on code you have not read.
