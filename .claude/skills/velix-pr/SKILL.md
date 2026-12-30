---
name: velix-pr
description: The Velix branch → commit → PR → CI → merge protocol, including what a PR description contains and when merging is allowed. Use whenever you commit, push, open a PR, are asked to "check CI and merge #N", start a new milestone part, or write a DECISIONS row.
---

# Velix PRs and merging

## The protocol (Filippo's rules, never bend them)
1. **Each milestone starts in plan mode.** Show the plan and wait for approval. A milestone ships as **one PR per part** (for example M10 PR 1 accessibility, PR 2 performance, PR 4 demo).
2. Branch from an up-to-date `main` with a short kebab name (`m10-performance`).
3. Small commits with clear messages. Every commit message ends with the attribution trailer your harness gives. In the original sessions that was `Co-Authored-By: Claude <model> <noreply@anthropic.com>`.
4. Push with `git push -u origin <branch>`. The remote is `git@github.com-personal:over-map/velix.git`, an SSH host alias for Filippo's personal GitHub account. `gh` has two accounts logged in, and **`over-map` must be the active one** (`gh auth status`). Never use the TomTom account for this repo.
5. `gh pr create`. The PR body ends with the line your harness gives (originally `🤖 Generated with [Claude Code](https://claude.com/claude-code)`).
6. **Merge yourself, only when every check is green** (Filippo, 22 Nov 2026: he doesn't want to be the bottleneck, so don't wait for "check CI and merge #N"). A PR merges once it holds what he asked for; visual work, after he has seen or accepted it.
   - `gh pr checks N`: if anything is pending, wait with one background `gh pr checks N --watch --interval 120` (you're woken when it ends). No repeated polling, no schedules. If something fails, read the log, fix, push, and wait again.
   - **Read the result before merging, as its own step:** `gh pr checks N` must print `pass` for every check. Never chain the merge to a command's exit code (`gh pr checks N && gh pr merge N` merged #123 on a failed run, 24 Dec 2026: the check printed `fail` and still exited 0).
   - When green: `gh pr merge N --merge --delete-branch`. It's a merge commit, never squash. Then `git checkout main && git pull --ff-only` and delete the local branch.
   - Auto-merge is blocked by the permission classifier. Don't try it.
   - A CI failure from GitHub infrastructure (504, "could not connect" while downloading packages) gets a rerun: `gh run rerun <id> --failed`. Ask Filippo first if he hasn't already said "rerun".
   - **No Mac runner: rerun without asking** (Filippo, 30 Dec 2026). Only when the run's annotation says "The job was not acquired by Runner of type hosted" and no step ran (`gh run view <id>`). Leave a few hours between reruns, and check githubstatus.com first. A failure in any step is a real one: read the log.
7. CI (`.github/workflows/ci.yml`, `macos-26`, about 14–16 min) runs:
   - the design-system guards: TokenGen, icons and styles up to date, no `systemName:` (SF Symbols), no colour literals outside `Generated/`;
   - the ride-report unit tests;
   - the build, unit tests and snapshots, and golden tests with the latest Lombardy pack.

## PR description
Write it in plain, short sentences. Include:
- what BUILD_PLAN asks;
- what was measured or seen, with numbers;
- what changed, grouped;
- what was dropped and why;
- the tests;
- anything pending.

If the PR promises something "before merge", either deliver it or edit the body (`gh pr edit N --body-file …`) before merging. Visual changes get phone screenshots or simulator side-by-sides with the design.

## DECISIONS.md
`docs/DECISIONS.md` is a table `| Date | Decision | Reason | Who |`, **newest first**. Add new rows directly under the header separator. Put the decision in bold, then the detail. Who is `Filippo` when he chose it and `Claude` when it was a technical call you made. Log every product or technical decision and every deviation from the design.
If a merge from main conflicts in DECISIONS, keep both sets of rows, newest first.

## Approval needed before
- any map-style or visual change (show it on the phone or as screenshots first);
- new copy not in the design files;
- anything that grows a region pack part (routing or map) past its 300 MB budget;
- new dependencies (they need an OSI licence and a THIRD_PARTY.md entry).
