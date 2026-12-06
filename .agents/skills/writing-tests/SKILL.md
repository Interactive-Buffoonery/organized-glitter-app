---
name: writing-tests
description: Use before writing, adding, changing, deleting, or reviewing tests in organized-glitter-app (Swift Testing unit tests in OrganizedGlitterTests, XCTest UI tests in OrganizedGlitterUITests). Covers "add tests for this", coverage requests, test cleanup, and reviewing the tests in a PR. Decides whether a test is warranted, picks the cheapest layer that can catch the regression, and keeps the suite small.
---

# Writing tests for Organized Glitter iOS

Every unit test runs on each pre-PR gate, and the routine fixture UI suite runs
on both iPhone and iPad, apart from a few device-specific and opt-in cases. A
test that protects nothing still costs time on every run, and it makes the suite
look safer than it is.

Section 6 overrides everything else in this skill.

Your goal is the **fewest tests that would catch a realistic regression**. Zero
new tests is often the right answer. Deleting a test that protects nothing is
as useful as adding one that does.

`CONTRIBUTING.md` already says to include the smallest test that proves
non-trivial behavior. This skill explains what that means here.

## 1. Decide whether a test is warranted

Write no new test for:

- copy, label, or localization changes (update any test that asserts the old
  string, then stop);
- colors, fonts, spacing, materials, or other visual polish (check it on a
  simulator instead);
- SwiftUI view wiring with no logic of its own: modifiers, navigation
  destinations, environment plumbing;
- constants, config, and type-only changes;
- code that hands values straight to `PocketBaseClient` with no branching.

When you add no test, give a one-line reason in the PR description (see the
report below). Don't add a filler test to satisfy a checklist or a reviewer.

## 2. Name the regression

Before you keep a test, write one sentence naming a realistic code change that
would make it fail and that no existing test already catches.

1. Search first. Grep `ios/OrganizedGlitterTests` and
   `ios/OrganizedGlitterUITests` for the model, session, or screen you are
   touching. Read what you find.
2. Write the sentence. Good: "If `LibrarySession` dropped a queued offline
   edit after reconnecting, the user's change would be lost." Bad: "Tests
   that the detail view loads."
3. If an existing test already catches it, extend that test or leave it alone.

**No sentence, no test.**

Cover the main success path plus one to three high-impact flows. A flow is high
impact when it is one of these:

- losing a crafter's data: failed saves, offline edits, reconnection,
  cancellation, deletes;
- auth, Sign in with Apple, keychain, or account deletion;
- account isolation: one account's records or cache leaking into another;
- analytics consent;
- the bug being fixed;
- the main error a caller actually handles.

Skip extra empty-input, boundary, and odd-format variants unless one of them is
the bug.

## 3. Pick the cheapest layer that can catch it

| What changed                                     | Where the test goes                                                                            |
| ------------------------------------------------ | ---------------------------------------------------------------------------------------------- |
| Pure logic: formatting, sorting, parsing, models | Swift Testing in `OrganizedGlitterTests`. No app launch.                                       |
| Library state, sync, offline edits               | Swift Testing against `LibrarySession` or the model, with a `URLProtocol` stub for the network |
| A flow only reachable through navigation         | Extend an existing UI test file with the right `-ui-testing-*` fixture argument                |
| Backend rules, hooks, or schema                  | Not here. That belongs in `organized-glitter-web`.                                             |

UI tests are the most expensive layer by far. Add one only when no unit test
can reach the behavior, such as navigation, focus, or a native control. Add
it to one of the existing files in `OrganizedGlitterUITests` instead of
creating a new file.

Test each behavior at one layer only.

## 4. Keep doubles rare

- **The network is the accepted seam.** Fake it with a `URLProtocol`
  subclass, and give the fake response the real PocketBase record shape with
  specific values. The suite already has close to thirty stubs, each private
  to its file. Add your case to the stub in the file you are extending, or to
  a shared fixture, before you write a new one.
- **The clock is another accepted seam.** Pass in a `now` closure the way
  existing code does. Don't wait for real time.
- **Established failure-injection seams are fine** when they protect a
  distinct failure, such as the `storageErase:` closure that makes analytics
  storage erasure throw.
- Use real models, real `LibrarySession` instances, and in-memory stores for
  everything else.
- If you think you need any other double, stop and ask Sarah. Name the
  collaborator and say why the real one can't run. In a non-interactive run,
  don't write the test. List it under "Not written (needs a double)".

## 5. Write it well

- Assert exact values: `#expect(item.title == "Starry Night")`, not only
  `#expect(item != nil)` or a count. Use `try #require` to unwrap, then assert
  on what you unwrapped.
- Use literals for expected values. Don't recompute them with the code under
  test.
- Test one behavior per test. Put near-identical cases in one
  `@Test(arguments:)` table of three to six cases, one per distinct outcome.
- **No real waiting.** Don't use `Task.sleep` or `Thread.sleep` to let state
  settle. Await the result, signal a gate, or move the injected clock. In UI
  tests, use `waitForExistence(timeout:)`.
- In UI tests, find elements by accessibility identifier or label. Don't
  assert visible copy unless the copy is the behavior.
- Don't commit a disabled test or an unconditional `XCTSkip`. Skip only for
  something missing from the environment, checked before the code under test
  runs.
- For a bug fix, write the regression test first and watch it fail.
- **Prove every kept test can fail.** Break the line it protects: flip the
  condition, return early, or delete the guard. Confirm the test fails, then
  revert. If it still passes, tighten it or drop it.

## 6. Never cut these without an equal replacement

This section overrides the rest of the skill. Before you delete, merge, or
weaken a test in these areas, name the test that still protects the same path
with an equal or stronger assertion. If you can't, keep it:

- destructive writes: deletes, and what happens when a delete or save
  response is lost;
- any path that could lose a crafter's data: offline edits, reconnection,
  cancellation, and failed-save retry;
- account deletion, sign-in, Sign in with Apple, and keychain storage;
- credentials and personal data kept out of logs;
- account isolation;
- analytics consent;
- archive and CSV import.

## 7. Check before you push

1. List the distinct failures your new tests catch. If several tests catch the
   same failure, merge or drop them. A small guard can still need several
   cases when each catches a different failure.
2. Scan your added lines:

   ```bash
   git diff origin/main...HEAD -U0 -- 'ios/OrganizedGlitterTests' 'ios/OrganizedGlitterUITests' \
     | grep '^+' | grep -nE 'Task\.sleep|Thread\.sleep|XCTSkip|: URLProtocol|!= nil\)|\.count =='
   ```

   Fix each hit, or keep it with a specific one-line reason in a comment.
   "Needed" is not a reason.

3. Run the pre-PR gate the way `CONTRIBUTING.md` describes.

## 8. Reviewing or cleaning up existing tests

- **Reviewing a PR:** apply sections 1 to 5 and report findings. Don't edit.
- **Cleanup PR:** delete a test only when another test that actually runs
  protects the same path with an equal or stronger assertion, or when the test
  can't fail. Respect section 6. Keep cleanup PRs separate from feature PRs.
- Don't edit tests you didn't write in a feature PR. Mention serious problems
  in your report.

## 9. Report

```
### Tests
**Kept**
- `LibrarySessionTests.keepsQueuedEdit`: catches <regression>; fails when <line you broke>

**Dropped or merged**
- `rejectsA`, `rejectsB` merged into one `@Test(arguments:)` table

**Doubles**
- none | `URLProtocol` stub for <endpoint>

**Not written (needs a double)**
- <test>: needs a double for <collaborator>

**PR Testing line** (when no tests were added)
No new tests: visual polish only. Checked on iPhone and iPad simulators.
```
