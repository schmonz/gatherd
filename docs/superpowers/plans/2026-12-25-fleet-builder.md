# Fleet Builder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every night, pet-power-plant builds every AUR and vendored package gatherd can install, and publishes them as signed files with a signed manifest.

**Architecture:** A host script boots Arch's cloud image on a throwaway overlay, copies in gatherd and the current packages, and runs a guest script that builds each package on its own. The host then treats the results as untrusted input: it checks, signs, publishes and prunes. No machine consumes the output yet; that is the next plan.

**Tech Stack:** bash, Python 3 (stdlib and PyYAML), QEMU/KVM, cloud-init, aurutils 23.3, GnuPG, systemd user units.

**Spec:** `docs/superpowers/specs/2026-09-15-fleet-package-repo-design.md`, §3, §4 and §8 step 1.

## Global Constraints

- x86_64 only; output goes under `repo/x86_64/`.
- The signing key never enters the VM.
- A package that fails keeps its previous version, and one failure never blocks the others.
- Two versions of each package are kept.
- The host is Linux Mint: it has no `pacman`, `vercmp` or `repo-add`. It has `bsdtar`, `genisoimage`, `rsync`, `jq`, `gpg` and QEMU 10.2.1.
- Host state lives in `${GATHERD_FLEET_DIR:-$HOME/.local/share/gatherd-fleet}`, called `$DIR` below: `images/`, `src/`, `runs/<timestamp>/`, `pkgcache/`, `repo/x86_64/`, `gnupg/`.
- Nothing is served on any network in this plan.
- Repo rules from `CLAUDE.md`: every `scripts/gatherd-check-*` has a `tests/<same-name>` and a line in `tests/gates`; claims about third-party tools are measured before they enter a comment.

## Measured on pet-power-plant, 2026-12-25

- Cloud image: `https://fastly.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2`, 570 MB, with `.SHA256` beside it. Btrfs root, which grows to fill a 60G overlay by itself.
- With a NoCloud seed ISO (volume id `cidata`, made by `genisoimage`), 8 CPUs and 16G, SSH answers about 58s after launch, and `pacman -Syu base-devel git python-yaml rsync` is done at 89s.
- **Two of ten boots never answered SSH** ("Connection timed out during banner exchange", for over two minutes). Cause unknown; their consoles were not captured. Hence the retry in Task 2. **Explained 2026-12-26:** on a busy host the seed CD was not there yet when cloud-init looked for it, so it never ran. The seed is now a virtio disk, announced through SMBIOS.
- `aur sync --database gatherd-fleet --no-view --no-confirm --cleanbuild --makepkg-args --skippgpcheck mbpfan` as an unprivileged user with passwordless sudo: builds, adds to the repo, exit 0. Rerun: "there is nothing to do".
- `aur build --database gatherd-fleet --no-confirm --syncdeps --new --cleanbuild --margs --skippgpcheck` in `packaging/nowayprompt`: exit 0, a bit over 2 minutes.
- `aur sync open-fprintd` in a bare VM fails: "Could not resolve all dependencies", missing `dbus-python`. gatherd's playbook installs `python-dbus` first and builds the fingerprint packages one at a time, installing each. The guest must do the same.
- Default `makepkg.conf` also emits a `-debug` package for each compiled one.
- `ssh` inside a script fed to `bash -s` eats the rest of the script. Use `ssh -n` unless stdin is meant.

## Results of the trial runs, 2026-12-25

Run on pet-power-plant from this branch, before merging, in a scratch directory with a throwaway key.

- First full night: 22m08s, 54m CPU, 18.8G peak (the VM's 16G included). 41 packages published, the 3 fingerprint ones failed: `pod2man` is in `/usr/bin/core_perl`, which only a login shell has on `PATH`.
- Second night, with that fixed: 8m18s, 44 of 44 published. That is the 43 on the list plus `aurutils`. No library findings.
- The official set installs together without conflicts. `yay` is EndeavourOS's own and is skipped.
- Disk: 2.5G published, 1.4G package cache, 4.4G in all.
- Five live boots in a row, and all four trial runs, answered on the first attempt. The boot hang has not recurred, so it is still unexplained.

## First real run, 2026-12-25

Installed from `main` at a8b6786 and started through the systemd unit: 33m12s, 1h27m CPU, 22.1G peak, 44 of 44 published, manifest signature good. 2.5G published. Slower than the trial's 22m; the unit runs at low CPU and disk priority.

## Changed after the final review

- One bad package is set aside at stage `publish` and keeps its last version. Only unusable results or the loss of over a quarter of the fleet refuse a whole run.
- Holds are applied again after all builds, and the set that will be published is the set that is checked.
- `retry` marks a package whose known finding no rebuild has been tried on yet.
- A rebuild of a package with a `pkgver()` function runs that first and then builds with `--holdver`; otherwise makepkg resets `pkgrel`.
- The aurutils in the VM is the vendored one, 20.5.8. The commands under "Measured" ran with that version.

## Review Focus

1. A hostile or broken guest returns a file whose name matches an already published package but whose contents differ. The published file must not change. (Task 4)
2. A run dies half way: host reboot, full disk, VM hang. The last manifest must stay valid and every file it names must exist. (Tasks 4 and 5)
3. A repackaged vendor binary has a permanently missing library. It must not be rebuilt with a new `pkgrel` every night. (Task 3)
4. A package leaves the AUR or is renamed. It is reported as failed, and its last version stays published. (Task 3)
5. The timer fires while a manual run is going. The second run exits at once and touches nothing. (Task 5)

## Files

| File | Responsibility |
|---|---|
| `group_vars/all/main.yml` | New `aur_*_packages` vars for names now inline in tasks |
| `scripts/gatherd-check-fleet-packages` | Prints the build list; fails if a playbook builds something not on it |
| `fleet/vm.sh` | Sourced library: fetch image, boot, SSH, stop |
| `fleet/guest-build` | Runs in the VM: builds, checks sonames, writes `results.json` |
| `fleet/publish` | Runs on the host: validates, signs, writes the manifest, prunes |
| `fleet/build` | Host entry point tying these together |
| `fleet/install` | Creates `$DIR`, the key, and the systemd user units |
| `fleet/gatherd-fleet.service`, `.timer` | Nightly run |

The spec wants `tests/test` to share the VM code. That is left out here: `tests/test` needs a hand-made base image to exercise, so changing it now would be untested. `fleet/vm.sh` takes its image as a parameter so it can be adopted later.

---

### Task 1: One list of what to build

**Files:** Create `scripts/gatherd-check-fleet-packages`, `tests/check-fleet-packages`. Modify `group_vars/all/main.yml`, `tests/gates`.

**Interfaces:**
- Produces: `gatherd-check-fleet-packages [--list|--official] [repo-root]`.
  - No option: gate. Exit 0 clean, 1 if a playbook builds a package missing from the list, 2 if it cannot run.
  - `--list`: one `aur <name>` or `vendored <name>` per line, in build order.
  - `--official`: one name per line, every package a playbook installs from the official repos.

**Rules:**
- The list is every `aur_*_packages` var in file order, then `vendored_packages`, then `vendored_slow_packages`. `aurutils` is excluded: the guest bootstraps it, and Task 3 publishes that build.
- New vars, placed before `aur_ti_base_packages`, in this order because each entry may need the ones before it:
  - `aur_ambient_light_packages`: `libmodule`, `clightd`, `clight`
  - `aur_applesmc_packages`: `mbpfan`
  - `aur_thinkpad_packages`: `thinkfan`
  - `aur_facetimehd_packages`: `facetimehd-firmware`, `facetimehd-dkms`
  - `aur_fingerprint_packages`: `fprintd-clients-git`, `open-fprintd`, `python-validity`
- The hardware tasks keep their literal names for now; the gate keeps the two in step. The delivery plan rewrites those tasks.
- Read the playbooks through `visit()` in `scripts/gatherd-check-aur-deps`, loaded the way `aur_deps_module()` in `scripts/gatherd-assert-packages-declared` does. Do not write a second parser. Note that `visit()` also yields hardware-gated events; ignore conditions here, since the builder serves every machine.

- [ ] **Step 1: Write `tests/check-fleet-packages`**, in the shape of `tests/check-electron`, with a fixture repo. Assertions:
  - the real tree exits 0
  - a task running `{{ aur_sync_command }} stray-pkg` with `stray-pkg` in no var exits 1 and prints `stray-pkg`
  - a vendored build looping over a name not in either vendored var exits 1 and prints it
  - an `aur sync` line that will not parse exits nonzero, never 0
  - `--list` on the real tree prints `aur fprintd-clients-git` before `aur open-fprintd` before `aur python-validity`, and `aur libticalcs` before `vendored titools`
  - `--list` prints no name twice
  - `--official` includes `python-dbus` and `broadcom-wl-dkms`, and excludes `firefox` (only ever removed) and `mbpfan` (AUR)
- [ ] **Step 2:** Run it. Expected: fails, no such script.
- [ ] **Step 3:** Add the vars and implement the script.
- [ ] **Step 4:** Run `tests/check-fleet-packages`. Expected: 0 failed. Add the gate and the suite to `tests/gates`, then run `tests/gates`. Expected: 0 failed. `gatherd-check-electron` now also covers the hardware packages; that is intended.
- [ ] **Step 5: Commit** "List every package the fleet builder must build".

### Task 2: Boot a VM reliably

**Files:** Create `fleet/vm.sh`, `tests/fleet-vm`.

**Interfaces:**
- Produces, for scripts that `source fleet/vm.sh`:
  - `vm_fetch_image <dir>`: downloads the image if the published `.SHA256` differs from the local copy; verifies; keeps the old image if the download or check fails; prints the image path
  - `vm_start <image> <run-dir>`: boots a fresh 60G overlay; returns 0 once SSH answers, 1 after 3 failed attempts
  - `vm_ssh <user> <command...>`: `ssh -n`; users are `root` and `builder`
  - `vm_push <src> <user>:<dest>` and `vm_pull <user>:<src> <dest>`: `rsync -a`
  - `vm_stop`: powers off, waits 30s, then kills
- Tunables: `VM_CPUS=8`, `VM_MEM=16384`, `VM_BOOT_TIMEOUT=180`, `VM_QEMU=qemu-system-x86_64`

**Rules:**
- SSH is forwarded from `127.0.0.1` only, on a free port chosen at start.
- A fresh keypair per run, in the run directory. The image's host key is generated at boot, so host-key checking is off for this loopback connection only.
- cloud-init creates `builder` with passwordless sudo and adds the key for it and `root`.
- On a boot timeout: kill QEMU, keep the console as `console.<attempt>.log`, retry on a new overlay.
- An `EXIT` trap stops the VM however the caller ends, and preserves the caller's exit code.

- [ ] **Step 1: Write `tests/fleet-vm`.** Stub part, run everywhere, with `VM_QEMU` pointing at a script that sleeps and `VM_BOOT_TIMEOUT=2`:
  - `vm_start` returns 1 after exactly 3 launches
  - three `console.*.log` files remain
  - no stub process survives, and none survives when the caller is killed with TERM
  - a corrupted download leaves the previous image in place and is reported

  Live part, only with `GATHERD_FLEET_LIVE=1`: boot, `vm_ssh builder id -un` prints `builder`, a pushed file comes back identical, `vm_stop` leaves no QEMU.
- [ ] **Step 2:** Run it. Expected: fails, `fleet/vm.sh` missing.
- [ ] **Step 3:** Implement. Run `tests/fleet-vm` and `shellcheck fleet/vm.sh`. Expected: 0 failed, no warnings.
- [ ] **Step 4:** Run the live part on pet-power-plant five times. Expected: five passes. If an attempt hangs, read its saved console and record the cause in this file.
- [ ] **Step 5:** Add the stub part to `tests/gates`. **Commit** "Boot a throwaway Arch VM for fleet builds".

### Task 3: Build everything, each package alone

**Files:** Create `fleet/guest-build`, `tests/fleet-guest-build`.

**Interfaces:**
- Consumes: `gatherd-check-fleet-packages --list` and `--official`.
- Produces: `guest-build --src <gatherd checkout> --repo <dir> --previous <manifest.json or absent>`, run as `builder`. Exits 0 when it completed, whatever failed to build. Writes `<repo>/results.json`:

```json
{"packages": [{"name": "clight", "pkgbase": "clight", "filename": "clight-4.11-1-x86_64.pkg.tar.zst",
               "findings": [], "built_against": {}, "retry": false}],
 "failed": [{"pkgbase": "zoom", "stage": "build", "log": "zoom.log"}]}
```

`stage` is one of `build`, `install`, `sonames`. `packages` lists the current version of every package in the repo database, so a failed package still appears with its old file.

**Steps the script performs, in order:**
1. `pacman -Syu`, with `OPTIONS` in a `makepkg.conf.d` drop-in set to `!debug`.
2. Build and install `packaging/aurutils`, and add the result to the repo.
3. Register `[gatherd-fleet]` as `file://<repo>`, `SigLevel = Optional TrustAll`. This is inside the throwaway VM only.
4. Install the `--official` set. This gives each build the dependencies gatherd's own gates guarantee, and gives the soname check the libraries real machines have.
5. For each list entry, with a 45-minute limit: `aur sync` or `aur build` using the exact flags under "Measured", then `sudo pacman -S --noconfirm` the result. On failure, record the stage, keep the log, continue.
6. Run `scripts/gatherd-assert-sonames --tsv` with `GATHERD_AUR_REPO=gatherd-fleet`.
7. Rebuild where needed, then write `results.json`.

**When to rebuild an unchanged version:**
- It has a soname finding that the previous manifest does not record for this same version, or
- `fleet_rebuild_with` in `group_vars/all/main.yml` (new: `mavernix: [wayfire]`) names a package whose installed version differs from `built_against` in the previous manifest.

A rebuild sets `pkgrel` to the current one plus `.1` (`1` → `1.1`, `1.1` → `1.2`) and runs `aur build -f` in the package's checkout. If the finding survives, it is recorded in `findings`, which is what stops the next night from trying again. If the published version did not have that finding, the new one is dropped from the repo and reported as failed at `sonames`, so the old version stays current.

- [ ] **Step 1: Write `tests/fleet-guest-build`** with stub `aur`, `pacman`, `sudo`, `makepkg` and `gatherd-assert-sonames` on `PATH`. Assertions:
  - one failing build leaves every other package built, and exits 0
  - `aur sync` for a name the AUR does not have: listed in `failed`, old file still in `packages`
  - build order equals `--list` order, and each package is installed before the next build
  - a build exceeding the limit (overridden to 1s) is recorded and killed
  - a new finding triggers exactly one rebuild, with `pkgrel=1.1`
  - a finding already in the previous manifest for the same version triggers none
  - a changed `wayfire` rebuilds `mavernix`; an unchanged one does not
  - a new version that adds a finding is dropped, and the previous file stays in `packages`
- [ ] **Step 2:** Run it. Expected: fails, script missing.
- [ ] **Step 3:** Implement in Python. Run the test. Expected: 0 failed.
- [ ] **Step 4:** On pet-power-plant, in a live VM, first check that the official set installs together: `pacman -S --noconfirm --needed $(gatherd-check-fleet-packages --official)`. If two packages conflict, record which here and exclude the hardware-only one by name in the script, with the reason.
- [ ] **Step 5:** Run `guest-build` in the live VM for the whole list. Expected: `failed` is empty, or every entry is explained here. Rerun in the same VM: nothing is rebuilt.
- [ ] **Step 6:** Add the suite to `tests/gates`. **Commit** "Build the fleet's packages one at a time in the VM".

### Task 4: Sign and publish

**Files:** Create `fleet/publish`, `tests/fleet-publish`.

**Interfaces:**
- Consumes: a directory pulled from the guest, holding package files and `results.json`.
- Produces: `publish --incoming <dir> --repo <dir> --gnupg <dir> --head <git sha>`. Exit 0 published, 1 refused with the old manifest untouched. Writes `<repo>/<file>`, `<repo>/<file>.sig` and `<repo>/manifest.asc`.
- `manifest.asc` is a clear-signed JSON document. One file, so content and signature can never disagree:

```json
{"format": 1, "gatherd_head": "<sha>", "built_at": "2026-12-26T03:10:00Z",
 "packages": [{"name": "", "version": "", "pkgbase": "", "filename": "", "sha256": "", "size": 0,
               "findings": [], "built_against": {}, "retry": false}],
 "failed": [{"pkgbase": "", "stage": "", "since": "2026-12-26"}]}
```

**Rules, treating everything incoming as hostile:**
- Accept only regular files directly in the directory, whose name matches `^[a-zA-Z0-9@._+:-]+\.pkg\.tar\.zst$`. Symlinks and `-debug` packages are ignored.
- `name`, `version` and `pkgbase` come from the archive's `.PKGINFO`, read with `bsdtar -xOqf`, never extracted to disk. The filename must equal `<name>-<version>-<arch>.pkg.tar.zst`, with arch `x86_64` or `any`.
- A filename already in the repo is never overwritten.
- Every file in the manifest must exist in the repo with a valid signature.
- Refuse the whole run if `results.json` is missing or malformed, or if it would drop more than a quarter of the packages in the current manifest.
- `since` carries over from the previous manifest for a package that is still failing.
- Order: copy and fsync packages, then signatures, then rename `manifest.asc` into place, then prune. Pruning keeps the two newest files per package by mtime and never removes one the manifest names.

- [ ] **Step 1: Write `tests/fleet-publish`** with a scratch GnuPG home and small package files built by `bsdtar`. Assertions:
  - a good run verifies with `gpg --verify manifest.asc`, and every `.sig` verifies
  - same filename, different contents: the published bytes are unchanged and the manifest's hash matches them
  - a filename that disagrees with `.PKGINFO` is refused
  - a symlink to `/etc/passwd` named like a package is ignored
  - `../x.pkg.tar.zst` in `results.json` is refused
  - no `results.json`: exit 1, `manifest.asc` byte-identical
  - losing more than a quarter of the packages: exit 1, `manifest.asc` byte-identical
  - killed between copying and the manifest rename (test hook `FLEET_PUBLISH_STOP_BEFORE=manifest`): the old manifest still verifies and every file it names exists
  - three versions in turn leave two; a pinned old version named by the manifest survives
  - a second night's failure keeps the first night's `since`
- [ ] **Step 2:** Run it. Expected: fails, script missing.
- [ ] **Step 3:** Implement in Python, stdlib only. Run the test. Expected: 0 failed.
- [ ] **Step 4:** Add to `tests/gates`. **Commit** "Sign and publish fleet packages from the host".

### Task 5: The nightly run

**Files:** Create `fleet/build`, `fleet/install`, `fleet/gatherd-fleet.service`, `fleet/gatherd-fleet.timer`, `tests/fleet-build`, `files/gatherd-fleet.asc`. Modify `scripts/gatherd-post-setup-notes`, `plans/TODO.md`, `README.md`.

**Interfaces:**
- Consumes: everything above.
- Produces: `fleet/build [--ref <git ref>]`, default `origin/main`. `$DIR/repo/x86_64/manifest.asc` is what the delivery plan reads. `files/gatherd-fleet.asc` is the public key CORE will install.

**`fleet/build`, in order:** take a non-blocking `flock` on `$DIR/lock`; refuse below 40G free; update `$DIR/src`; `vm_fetch_image`; `vm_start`; push the checkout, the current packages and `pkgcache/`; run `guest-build`; pull results and `pkgcache/`; `vm_stop`; `publish`. Keep the last 7 run directories, without their disk images. The host reads `results.json` only through `publish`. The service runs `$DIR/src/fleet/build`, so the builder updates itself from `main`; a run uses the version it started with.

**`fleet/install`:** creates `$DIR`, clones `src/`, makes an ed25519 signing key with no passphrase in `$DIR/gnupg` (mode 0700; unattended signing needs it) unless one exists, exports the public key, links and enables the timer. It prints, and does not run, `sudo loginctl enable-linger $USER`.

**Units:** `OnCalendar=*-*-* 03:00`, `Persistent=true`, `TimeoutStartSec=6h`, `Nice=10`, `IOSchedulingClass=idle`.

- [ ] **Step 1: Write `tests/fleet-build`** with the VM functions, `guest-build` and `publish` stubbed. Assertions:
  - a second run while the lock is held exits 0 at once, says so, and calls nothing
  - `vm_start` failing: nonzero exit, `publish` never called
  - `guest-build` dying: `vm_stop` still called, `publish` never called
  - too little disk: nonzero exit before any download
  - `$DIR/gnupg` never appears in any `vm_push` argument
  - the eighth run removes the first run directory
- [ ] **Step 2:** Run it. Expected: fails. Implement `fleet/build`. Run again. Expected: 0 failed.
- [ ] **Step 3:** Write `fleet/install` and the units. Check with `systemd-analyze --user verify fleet/gatherd-fleet.service fleet/gatherd-fleet.timer`. Expected: no output.
- [ ] **Step 4:** Add the suite to `tests/gates`, run `tests/gates` and `ansible-lint`. Expected: clean. **Commit** "Run the fleet builder every night".
- [ ] **Step 5 (human):** merge and push, since the builder clones `main`.
- [ ] **Step 6:** On pet-power-plant, run `fleet/install`, then `systemctl --user start gatherd-fleet.service`. Expected: `gpg --verify manifest.asc` is good, and its package count equals the `--list` count, plus `aurutils`, plus any extra members of split packages. Record wall time, peak disk and repo size here.
- [ ] **Step 7:** Start it again. Expected: nothing rebuilt, same filenames, newer `built_at`.
- [ ] **Step 8 (human):** `sudo loginctl enable-linger schmonz` on pet-power-plant.
- [ ] **Step 9:** Commit `files/gatherd-fleet.asc`. Add one verify line: `Fleet builder ran last night: on pet-power-plant, \`gpg --homedir ~/.local/share/gatherd-fleet/gnupg -d ~/.local/share/gatherd-fleet/repo/x86_64/manifest.asc | jq '.built_at, .failed'\` shows last night and an empty list.` Update the TODO's fleet entry to say delivery is next, and add a short README section. **Commit** "Record the fleet builder's key and how to check it".

## What this plan does not do

- Serve the packages, or change how any machine installs anything. Next plan.
- Alert when a run fails. Until machines read the manifest's age, the verify line is the only check.
- Reduce load on any small machine yet. That arrives with delivery.
