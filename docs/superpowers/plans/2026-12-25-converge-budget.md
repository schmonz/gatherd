# Converge Budget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Know what is still heavy in a converge, remove it or justify it, and make it a test failure for heavy work to come back.

**Architecture:** `tests/vm-converge` gains a small-machine profile and a machine-readable measurement of every task. The results decide each item in one pass, and the final numbers become limits the same script enforces.

**Tech Stack:** as in the delivery plan, plus Ansible's callback plugins and cgroup accounting.

**Spec:** `docs/superpowers/specs/2026-09-15-fleet-package-repo-design.md`, §7, and "gatherd must not have big, slow, resource-intensive steps" in `plans/TODO.md`. **Requires** the delivery plan merged; the stick plan is independent.

## Added 2026-12-26: carry the speech model, do not start a browser for it

Asked for by the human: a download left for later is a download over a hotel's network.

Measured on atm-card, headless Waterfox 6.7.10, anonymous memory: an empty profile peaks at 827M; with the add-on fetching its model, 1020M. The model is a 46 MB download. The gigabyte is the browser.

The model is kept in the profile as ordinary files, `storage/default/moz-extension+++<id>/{.metadata-v2,idb}`, 57M, 46 MB compressed. Copied into a fresh profile it loads with no download and no unpacking (`Loading HCL` logged, `extracting` not, nothing in the HTTP cache), **if** the add-on has the same id there, set through `extensions.webextensions.uuids` in `prefs.js`. With another id it hangs: the database records its owner.

- A vendored package, `waterfox-speech-model-de`, whose build runs Waterfox headless once, in the fleet's VM, with a fixed id. It then reaches machines, and the stick, like any other package.
- `roles/fleet/tasks/configure.yml` copies it into a Waterfox web app profile that has never been started, and writes the id to its `prefs.js`. Never to `user.js`, which is applied at every start and would reset the other add-ons' ids. A profile that has been started already is left alone.
- If the add-on ever changes how it stores models, it downloads one, as today.

## Results, 2026-12-26

A fresh converge on 2 CPUs and 2G, from pet-power-plant at bda6ff0:

| | CPU | Memory | Received | Written |
|---|---|---|---|---|
| CORE | 236s | 104M | 0 | 31 MB |
| REST | 496s | 375M | 3484 MB | 12.0 GB |

Memory is anonymous memory. It was 989M before the speech model stopped being fetched by a browser. The three costliest tasks are the package transactions and the hashing of 2.7 GB; nothing else is over 25s.

**These are slow seconds.** The host was at 97 C with its fan at full speed, and ran the reference loop in 10.05s where atm-card takes 1.64. A CPU second here is about a sixth of one there. The limits in `tests/budget.json` are written for that speed, with 40% to spare on totals, and `check-budget` declines to judge at a very different one. If the machine is ever cooled, measure again and replace them.

Pipelining was not measured apart from the rest: Ansible turns it off for tasks that go through `su`, so it only helps root's.

## Global Constraints

- The requirement, from the TODO: a step that compiles, repackages hundreds of MB, or needs gigabytes of RAM does not belong on the machine being configured.
- Each heavy item is dropped, prebuilt, or made opt-in per machine. Nothing the user relies on is dropped without asking.
- Limits are on things a VM measures repeatably: CPU seconds, peak memory, bytes received, bytes written. Never wall time.

## Known before starting

- Before delivery: 13m26s of CPU and a 10.7G peak on atm-card (2026-12-23); 39m59s and 6.1G on squirrel-zapper (2026-09-14).
- Before delivery, a fresh converge in the VM: REST 60m34s of CPU and a 6.6G peak, 71% of its task time spent building packages. After builds, the costliest tasks were installing `rest_packages` (74s), the speech model (41s), web app entries (31s) and icons (28s), and waiting for PIA (24s).
- In the VM, CORE alone took 4m11s of wall time and 4m15s of CPU for 220 tasks, about 1.1 seconds a task, with a 134M peak. Every machine waits for CORE before its login screen, and it does nothing heavy, so the cost is most likely Ansible starting a process per task. That makes CORE a likely first target.
- Ansible's `profile_tasks` output is already in the journal.
- The T60 and the MacBook Air cannot be reached from here, so they are measured by a script the human runs.

## Review Focus

1. A limit so tight that ordinary package growth trips it. It must fail for a new kind of work, not for a bigger LibreOffice. (Task 3)
2. A limit so loose that a `cargo build` fits under it. (Task 3)
3. Work moved out of the measured unit into a user service or a first login, so it looks gone. (Task 1)
4. Speeding CORE up by skipping a check that made it safe. (Task 2)
5. A package removed from the lists that something still uses at run time. (Task 2)

---

### Task 1: Measure

**Files:** Create `tests/lib/measure-converge.py` (an Ansible callback plugin), `scripts/gatherd-measure-converge`, `tests/measure-converge`. Modify `tests/vm-converge`.

**Interfaces:**
- The callback writes one JSON line per task: `play`, `task`, `file`, `seconds`, `cpu_seconds`, `rx_bytes`, `written_bytes`, from cgroup and `/proc/net/dev` deltas.
- `tests/vm-converge --profile small home`: 2 CPUs, 2G RAM, 1G swap. Writes `converge.json` with the lines above and totals per unit: `cpu_seconds`, `memory_peak`, `rx_bytes`, `written_bytes`, `installed_bytes`. It also records the same totals for every other unit and user session for 10 minutes after REST ends.
- `scripts/gatherd-measure-converge`: prints the same totals for the last CORE and REST runs on a real machine, from the journal and `systemctl show`. Read-only, no root.

- [ ] **Step 1: Write `tests/measure-converge`:** the callback on a three-task playbook attributes a busy loop, a sleep and a 5 MB write to the right tasks; the script reads a captured journal fixture, and says so when a run has rotated out.
- [ ] **Step 2:** Run, fail, implement, pass. Add to `tests/gates`.
- [ ] **Step 3:** Run `small` for `home`. Expected: it completes in 2G without the OOM killer. Commit the ten costliest tasks by each measure into this file, with anything heavy found outside the two units. **Commit** "Measure what each converge task costs".

### Task 2: Decide and act

**Files:** whichever tasks the table names; `group_vars/all/main.yml`; `CLAUDE.md`.

Work down the Task 1 table until every remaining task is under 20 CPU seconds and 100 MB written, or has a stated reason. Known candidates, each to be confirmed by the numbers first:

| Candidate | Expected action |
|---|---|
| CORE's per-task overhead | Turn on Ansible pipelining if `become_method: su` allows it (measure; it may not). Merge runs of `lineinfile` on the same file into one task. Loop inside one module call where the module takes a list. |
| Web app desktop entries (31s in the VM), icons (28s) | One process for the whole list instead of one per app |
| Speech model warm-up (starts a browser, up to 300s) | Defer to first use, as the stick plan does |
| Firmware updates in REST | Move to a weekly timer |
| LibreOffice, Signal, JetBrains Toolbox and other large packages | Do not decide. List size and last-used date, and put the question to the human at the end |
| DKMS modules | Keep. State the CPU cost per machine that needs one |

- [ ] **Step 1:** For each item acted on: record before, change it, rerun `small home`, record after. Keep a change only if it saves at least 5 CPU seconds or 50 MB. One commit each.
- [ ] **Step 2:** Rerun every scenario from the delivery plan, and the stick plan's if merged. Expected: pass.
- [ ] **Step 3:** Write the list of opt-in questions for the human, with sizes, at the end of this file.

### Task 3: Hold the line

**Files:** Create `tests/budget.json`, `tests/lib/check-budget`, `tests/check-budget`. Modify `tests/vm-converge`, `CLAUDE.md`, `plans/TODO.md`, `scripts/gatherd-post-setup-notes`.

**Interfaces:**
- `budget.json`: for `core` and `rest`, limits on `cpu_seconds`, `memory_peak`, `rx_bytes`, `written_bytes`; for any single task, `cpu_seconds: 60` with a named exception list, each with a reason.
- Totals are the measured figure plus 25%, except `memory_peak`, which is a flat 1 GiB for REST, or the measured peak plus 25% if that is higher. The per-task limit is what catches a new compile; the totals catch many small additions.
- `check-budget converge.json budget.json`: exit 0, or 1 naming each limit, the figure, and the three costliest tasks behind it.

- [ ] **Step 1: Write `tests/check-budget`:** within limits passes; one task over 60 CPU seconds fails and is named even when totals are fine; an excepted task passes; a missing measurement fails rather than passing; a stale exception naming no task fails.
- [ ] **Step 2:** Run, fail, implement, pass. `tests/vm-converge --profile small home` ends by running it.
- [ ] **Step 3:** Prove it works: on a scratch branch add a task that runs `openssl speed -seconds 65 sha256`, run it, and see it named. Discard the branch.
- [ ] **Step 4:** `CLAUDE.md`: a short "Converge budget" section saying what to do when it fails. TODO: delete the "big, slow, resource-intensive steps" section. Verify line: `On the T60 and the MacBook Air, \`gatherd-measure-converge\` after a repave shows REST under the limits in tests/budget.json.` **Commit**, final review, fixes, merge, push.
