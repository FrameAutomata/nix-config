---
name: validate-finding
description: Use before calling a bug bounty finding confirmed, before drafting a report, or whenever a suspected vulnerability needs proof. Turns a suspicion into reproduced evidence, or into a rejection with the reason.
---

# Validate a finding

A finding is **suspected** until this procedure produces evidence someone else
could reproduce from the write-up alone. Spotting vulnerable code or an odd
response is identification. Showing what an attacker actually gets is
validation. Keep the two apart, and never report the first as the second.

## Before sending anything

1. Re-read `scope.txt` and `program.md`. Confirm the exact host is in scope and
   the bug class is not on the program's excluded list.
2. Open or create `findings/<short-slug>.md` (format at the end) with status
   `suspected` and the hypothesis in one sentence: which input, which flaw,
   what an attacker gains.
3. Write down what result would settle it before testing, for example
   "account B's invoice JSON comes back in account A's session".

## Proving it

- Go one step at a time. After each request, read what came back: status,
  headers, body, any `Location` redirect, any `Set-Cookie`, and whether state
  changed. A request being sent is not a step succeeding.
- Follow redirects and multi-step flows to the end. Check the resulting state
  from a second session or a fresh request instead of trusting the first
  response.
- Use only accounts you control. For access-control bugs, use two of your own
  accounts as attacker and victim. Never read, change or delete a real user's
  data beyond the single smallest record that shows the flaw, and stop there.
- Use the smallest harmless payload that shows the impact: a unique marker
  string, `document.domain` instead of a cookie grab, a benign
  out-of-band callback. Nothing destructive or noisy.
- Log every hypothesis and why it failed in the findings file. After three
  failed attempts at the same approach, change approach or ask the user. Do not
  keep retrying small variations.

## Stop and ask the user before

- anything that could affect other users, availability or data integrity:
  bulk requests, modifying or deleting records, triggering emails, texts or
  payments;
- using any credential, token or key you found;
- anything `program.md` does not clearly allow;
- automated scans or high-volume tools.

## Confirmed means every box is ticked

- [ ] Reproduced at least twice from a clean state (fresh session or request),
      with the exact requests recorded.
- [ ] The impact is demonstrated, not inferred. "Could lead to account
      takeover" is a claim; "obtained account B's session token" is a result.
- [ ] The usual false positives are ruled out: a cached response, your own
      data, a staging or sandbox host, intended behaviour, an error or WAF page
      mistaken for success.
- [ ] Still in scope, and not an excluded bug class.

If any box is empty, the status stays `suspected`, or becomes `rejected` with
the reason. For a bug found in source code, the `fp-check` plugin is a thorough
second opinion; it ships turned off, so suggest the user enable it rather than
skipping this check.

Only a `confirmed` finding goes into a report draft; the `report-writing` skill
covers that. The user submits reports; never submit one or contact the program
yourself.

## findings/<short-slug>.md

~~~markdown
# <bug class> in <where> lets <attacker> <impact>

Status: suspected | confirmed | rejected
Asset: <host and endpoint>
Bug class: <e.g. IDOR, stored XSS>
Severity estimate: <and why; CVSS if the program uses it>

## Hypothesis

## Steps to reproduce
<numbered and exact; raw requests in fenced blocks, secrets redacted>

## Evidence
<response excerpts that show the impact, with timestamps>

## Impact
<what was demonstrated; then, separately, what is plausible but not shown>

## Attempts log
<what was tried and why it failed>
~~~
