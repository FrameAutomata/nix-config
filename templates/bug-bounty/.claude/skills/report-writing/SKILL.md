---
name: report-writing
description: Use to draft a bug bounty report from a confirmed finding, or to answer a triager. Impact-first HackerOne-style draft, title formula, reproduction steps a triager can follow cold, severity that matches what was shown, and a pre-submit checklist.
---

# Write the report

Only a finding whose file in `findings/` says `Status: confirmed` gets a report.
If it is still `suspected`, run the `validate-finding` skill first. Write the
draft to `findings/<slug>-report.md` next to the finding file, and keep
screenshots and saved responses in `findings/<slug>-evidence/`. The user
reviews and submits; never submit or contact the program yourself.

## The rule everything else follows

State what you demonstrated, nothing more. Not "could potentially allow" or
"may lead to": either the evidence shows it or it stays out of the report.

```
WEAK:   This could potentially allow an attacker to access user data.
STRONG: Any logged-in user can read another user's order history by changing
        user_id. With two test accounts, account A (ID 123) retrieved account
        B's (ID 456) orders, including shipping address.
```

Plausible consequences you did not show can go in one clearly labelled
sentence ("Not tested: ..."), never in the title or the severity.

## Title

```
<bug class> in <exact endpoint or feature> lets <attacker> <impact on whom>
```

- IDOR in GET /api/v2/invoices/{id} lets any logged-in user read other customers' invoices
- Stored XSS in profile bio runs in the admin panel when an admin views the profile
- Missing authorization on POST /api/admin/users lets a logged-out visitor create users

Not: "IDOR found", "Broken access control", "Security issue in API".

## Report body (HackerOne layout)

~~~markdown
## Summary
One paragraph: what is wrong, where (method, endpoint, parameter), what an
attacker gets, and what access they need. Lead with the impact.

## Steps to reproduce
Setup:
- Account A (attacker): <test account handle>, ID <n>
- Account B (victim): <test account handle>, ID <m>
- Both are ordinary accounts created through normal sign-up

1. Sign in as account A.
2. Send this request:
   ```http
   GET /api/v2/resource/<m> HTTP/1.1
   Host: <in-scope host>
   Authorization: Bearer <ACCOUNT_A_TOKEN>
   ```
3. The response contains account B's data:
   ```json
   {"id": <m>, "email": "<account B's alias>", ...}
   ```

Expected: 403. Actual: 200 with account B's data.

## Impact
What the evidence shows, in plain terms: which data or action, for which users,
with what access. Then, labelled separately, anything plausible but not tested.

## Severity
CVSS vector in the version the program asks for (the `cvss-scoring` skill
produces v4.0), and one sentence tying each important metric to the evidence.

## Suggested fix
One or two sentences. No lecture.

## Supporting material
Screenshots or a short screen recording from the evidence folder.
~~~

Redact real tokens and session cookies. Use the program's required test-account
alias, never a real person's data.

## Severity that survives triage

- Score what you showed, not the worst case. Overclaiming costs credibility
  and usually gets downgraded anyway.
- Check the program's own severity table in `program.md` or its policy page
  before the CVSS calculator; programs often override CVSS.
- Questions that legitimately raise severity, each answered from evidence:
  other users' sensitive data exposed? account takeover or privilege
  escalation? no victim interaction needed? affects every user rather than a
  narrow condition? reachable from the internet without special access?

## Pre-submit checklist

- [ ] Title follows the formula and names the endpoint
- [ ] First sentence states the impact plainly
- [ ] Steps work copy-pasted from a fresh session, with exact requests
- [ ] The response that proves it is included
- [ ] Two of your own accounts used for anything about access between users
- [ ] Severity matches the impact described, in the program's CVSS version
- [ ] No "could potentially", "may allow", "seems to"
- [ ] Endpoint paths and parameter names checked for typos
- [ ] Short enough to read in two minutes; triagers skim
- [ ] Asset and bug class are in scope; secrets redacted

## Tone

Write to a person. First person ("I sent..."), short paragraphs, numbered
steps, no explanation of what the bug class is.

## When a triager pushes back

Answer with evidence, calmly, once: the exact request and response, the
account setup, or a recording. If they say it is a duplicate, by design, or out
of scope, ask the user how to reply instead of arguing. Never retest outside
scope or beyond the program's rules to strengthen a case.
