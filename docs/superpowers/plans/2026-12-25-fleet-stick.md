# Fleet USB Stick Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command on pet-power-plant fills a USB stick, and a repave with that stick inserted downloads only package databases, what has changed since, and a few small files.

**Architecture:** The nightly build also collects the official packages a repave needs. `fleet/write-stick` copies those, the fleet repo and the larger direct downloads onto a mounted ext4 filesystem labelled `GATHERD`. On the machine, a small helper mounts it read-only, and the existing mechanisms use it: `gatherd-fetch-fleet --stick`, a second pacman `CacheDir`, and git's `insteadOf`.

**Tech Stack:** as in the delivery plan.

**Spec:** `docs/superpowers/specs/2026-09-15-fleet-package-repo-design.md`, §5.2 and §2. **Requires** `2026-12-25-fleet-delivery.md` to be merged.

## Global Constraints

- ext4, label `GATHERD`. Package names contain colons, which FAT and exFAT do not allow.
- The stick holds no secrets.
- A missing, old, damaged or half-written stick never makes a repave worse than having none.
- No tool in this plan formats or partitions a device. The human does that once, from printed commands.
- A repave with no network at all is out of scope.

## Measured, 2026-12-25

- pacman with a second, read-only `CacheDir` holding a package and its `.sig`: uses it, downloads only what is absent from it, and works with every mirror unreachable. A damaged file there is ignored and downloaded again. A `CacheDir` that does not exist produces no error.
- `CacheDir` lines work from a file named by `Include` inside `[options]`. With that file empty, pacman uses its default.
- Base install 1.69 GiB (891 packages); what gatherd adds, 2.77 GiB, of which 1.98 is fleet packages.
- Direct downloads on a converged machine: browser extensions 46M; Waterfox profiles 241M, of which the speech model is about 44M; Vencord 4.1M; web app icons 1.6M; dotfiles under 1M.
- `GIT_CONFIG_COUNT`/`KEY`/`VALUE` with `insteadOf` clones from a local mirror while the clone's stored `origin` stays the real URL.

## Changed after the final review

- No git mirrors, and no `gatherd-stick env`: see the spec, §5.2. `files/extensions/` is all that is left beside packages.
- pacman sees `/run/gatherd/stick-cache`, links to the official packages that match `SHA256SUMS`, not the stick. Measured by the reviewer: a file of the right size with wrong contents on a read-only cache aborts the transaction every time.
- `write-stick` insists on a mountpoint labelled `GATHERD`, refuses one whose directories are symlinks, and holds the builder's lock.
- `fleet/build` takes the official set out of the VM before `pacman -Sc`, which cleans every `CacheDir`, and checks it against a list.
- `tests/vm-converge` gained `stick_old`.

## Review Focus

1. The stick is pulled out in the middle of REST. The run must carry on from the network. (Task 2)
2. The stick was written months ago. Nothing may be downgraded, and no partial upgrade may result. (Tasks 2, 3)
3. Writing the stick is interrupted. The result must be recognised as incomplete, not used as if whole. (Task 1)
4. Someone else's stick carries the same label. Nothing unsigned from it may be installed. (Task 2)
5. The stick is slower than the network. It must not be slower than having none by more than a few minutes. (Task 3)

## Files

| File | Responsibility |
|---|---|
| `fleet/guest-build` | Also downloads the official packages a repave needs |
| `fleet/write-stick` | Fill or refresh a mounted stick |
| `scripts/gatherd-stick` | Mount, check, configure and release a stick |
| `postinstall` | Use the stick's cache during the install |

---

### Task 1: Write the stick

**Files:** Modify `fleet/guest-build`, `fleet/build`, `tests/fleet-guest-build`, `tests/fleet-build`. Create `fleet/write-stick`, `tests/fleet-write-stick`.

**Interfaces:**
- `guest-build` leaves in `/fleet/official/` every package and `.sig` in the closure of `tests/base-manifest.txt` plus `--official`, plus the runtime dependencies of every fleet package. It resolves them with `pacman -Sw` against an empty local database, after adding `[endeavouros]` with its keyring, so `yay` and the `eos-*` packages are included. `fleet/build` keeps the result in `$DIR/official/`, replaced as a whole after a good run. This cache also replaces `pkgcache/`.
- Layout: `fleet/` (`manifest.asc`, packages, signatures), `official/`, `git/<name>.git` (bare mirrors: `dotfiles`, `gatherd`, `chromebook-linux-audio`, `cros-keyboard-map`, the tablet-mode repo), `files/extensions/`, and `COMPLETE`.
- `COMPLETE` holds the fleet manifest's `built_at`, gatherd's HEAD, and the byte count of each directory. It is deleted first and written last, after `sync -f`.
- `fleet/write-stick [MOUNTPOINT]`: without an argument, finds a mounted filesystem labelled `GATHERD`, or mounts one with `udisksctl`. Refuses if it is not ext4, if two match, if it is read-only, or if there is too little room. Uses `rsync --delete` so a refresh copies only changes. If no stick is found, prints the exact `mkfs.ext4 -L GATHERD` instructions, with `lsblk` output, and runs neither.

- [ ] **Step 1: Write the tests.** `fleet-write-stick`, with a directory standing in for the mount through a test hook: a full write has every part and `COMPLETE`; killed half way leaves no `COMPLETE`; a second write copies only what changed; an exFAT mount, two sticks and a full stick are refused with a reason; no path from `gnupg/` or `vault/` is ever read. `fleet-guest-build`: the closure step failing does not stop fleet packages being published.
- [ ] **Step 2:** Run, fail, implement, pass. Add to `tests/gates`.
- [ ] **Step 3:** One full build on pet-power-plant, then `write-stick` to an ext4 image mounted with `udisksctl loop-setup`. Record the size here. **Commit** "Fill a USB stick with everything a repave downloads".

### Task 2: Use the stick

**Files:** Create `scripts/gatherd-stick`, `tests/stick`. Modify `scripts/gatherd-await-and-run`, `scripts/gatherd-install-fleet`, `site-async.yml`, `roles/system/tasks/fleet_repo.yml`, `roles/desktop/tasks/rest.yml`, `scripts/gatherd-fetch-browser-extension`.

**Interfaces:**
- `gatherd-stick start`: wait up to 15s for `/dev/disk/by-label/GATHERD`; mount read-only with `nosuid,nodev,noexec` on `/run/gatherd/stick`; require `COMPLETE`; write `/etc/pacman.d/gatherd-cachedir.conf` with the default cache first and the stick's `official/` second. Exit 0 in use, 3 no usable stick.
- `gatherd-stick stop`: empty that file, unmount lazily. Safe to run at any time, and run by `ExecStopPost=` as well.
- `gatherd-stick env`: prints the `GIT_CONFIG_*` assignments for the mirrors present.
- CORE adds `Include = /etc/pacman.d/gatherd-cachedir.conf` under `[options]`, with an empty file behind it.

**Behaviour:**
- `gatherd-await-and-run` starts the stick only when REST is owed. The stick does not skip the wait for real connectivity, since pacman still needs current databases.
- On a repave, `gatherd-fetch-fleet --stick` prefers the stick's manifest (spec §5.1 step 2). On a converged machine the newest manifest wins, whatever the source.
- Everything from `fleet/` passes the same signature and hash checks. Official packages are checked by pacman. Git mirrors and extensions are not signed: extensions keep their existing verification, and `git/` is used only on a repave, with `origin` left pointing at the real URL.
- The speech model is not on the stick, because only a running Waterfox can fetch it. With a stick in use, "Download the speech model" is skipped and Waterfox gets it on first use.

- [ ] **Step 1: Write `tests/stick`** with loop images under `unshare -rm`: no stick, no `COMPLETE`, a wrong filesystem, a stick removed while in use, `stop` twice, and a power cut leaving a `CacheDir` for a stick that is gone (pacman must still work). `fetch-fleet` gains: a stick with a package signed by another key is ignored for that package; an old stick on a converged machine changes nothing.
- [ ] **Step 2: Add scenarios** to `tests/vm-converge`, with the image from Task 1 as a second virtio disk:
  - `stick`: bytes received by the guest during CORE and REST under 200 MB; everything installed; second run `changed=0`.
  - `stick-pulled`: the disk is hot-unplugged through the QEMU monitor during the fleet tier; the run still completes.
  - `stick-old`: a stick whose `official/` is from an earlier build, with some packages superseded; ends with the current versions, and `pacman -Qu` lists nothing the network run would not.
- [ ] **Step 3:** Run, fail, implement, pass. **Commit** "Repave from a USB stick when there is one".

### Task 3: The install itself, the straw, and shipping

**Files:** Modify `postinstall`, `README.md`, `scripts/gatherd-post-setup-notes`, `plans/TODO.md`.

- [ ] **Step 1:** `postinstall`: mount the stick if present, pass `--cachedir /var/cache/pacman/pkg --cachedir <stick>/official` to its pacman calls, clone gatherd through the mirror and then set `origin` and fetch. A failure of any of this falls back to what it does today. Exercise it in the VM in an `arch-chroot`, as the WiFi driver was.
- [ ] **Step 2: Scenario `straw`:** `stick` again with the guest limited to 5 Mbit/s by `tc`. Expected: REST completes in under 30 minutes. Run it once without the stick too, and record both times here.
- [ ] **Step 3:** README section "Before you travel": `fleet/write-stick`, and refresh it just before leaving. Verify line: `Repaved with a GATHERD stick on a slow network: REST finished in about the time it takes at home.` Delete the TODO's USB mirror item. **Commit**, final review, fixes, merge, push.
- [ ] **Step 4 (human, not blocking):** format a real stick once with the printed command, then run `fleet/write-stick`.

What the EndeavourOS installer downloads before `postinstall` runs still comes from the network. The Arch installer plan removes that.
