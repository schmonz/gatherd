# Fleet Delivery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** gatherd's machines install every AUR and vendored package from pet-power-plant's signed repo, at home or over Tailscale, and never build one during a converge.

**Architecture:** pet-power-plant serves its repo directory read-only over HTTP. On each machine, `gatherd-fetch-fleet` verifies the signed manifest, downloads what the machine wants into a root-owned local repo, and pacman reads only that. REST does all official-repo work first, then fetches and installs fleet packages one by one, then configures them. A timer retries REST when something changes.

**Tech Stack:** Python 3 stdlib, POSIX sh, Ansible, pacman 7.1, systemd, the VM library from `fleet/vm.sh`.

**Spec:** `docs/superpowers/specs/2026-09-15-fleet-package-repo-design.md`, §2, §4, §5.1, §5.3 to §5.6, §6, §7 (gate, toolchains, migration), §9.

## Global Constraints

- CORE installs no packages and uses no network.
- No converge builds an AUR or vendored package. DKMS modules excepted.
- An unreachable or misbehaving source costs only the packages it holds.
- gatherd does not automate or alter how Tailscale is set up or joined.
- `[gatherd-fleet]`: one server, `file:///var/cache/gatherd-fleet`, root-owned, `SigLevel = PackageRequired DatabaseOptional`.
- Signing key fingerprint: `F00BD7F3B39D773ACF4D8C9EA219FE22522A3274`; public half in `files/gatherd-fleet.asc`.
- The served repo is never reachable from the public internet.
- A task that only carries converged machines forward gets a `MIGRATIONS.md` entry in the same commit.
- Claims about third-party tools are measured before they enter a comment.

## Measured, 2026-12-25

- **An unattended gatherd VM works.** From Arch's cloud image on pet-power-plant: add `[endeavouros]` and `[multilib]`, install every name in `tests/base-manifest.txt` with `yes | pacman -S --needed --ask 4 --overwrite '/usr/share/libalpm/*'`, create a user, run EndeavourOS's `setup_sway_isomode.bash <user>`. Then `site-core.yml` ran 220 tasks and failed only on "Read deployed git HEAD", because the copied checkout was not owned by root. `site-async.yml` failed one tier, at "Configure firewall default zone", because the cloud image does not run `firewalld`; the base must enable it, as a Calamares install does.
- **Baseline for a fresh converge** in that VM (6 CPUs, 8G): REST took 33m30s, 60m34s of CPU, 6.6G peak, and touched swap. Building packages was about 1420 of 2008 seconds of task time, 71%. CORE took 4m11s, 4m15s of CPU, 134M peak.
- In QEMU user networking the guest reaches the host's loopback at `10.0.2.2`.
- `broadcom-wl-dkms` and `firefox` install in an `arch-chroot`, and the module builds for the chroot's kernel (7.3.11) while a different one (7.3.8) is running.
- `gpgv --keyring K --output OUT manifest.asc`: exit 0 and the JSON when good; exit 1 when tampered, **but OUT is written anyway**. Never read OUT before checking the status.
- pacman's copy of a `file://` database is byte for byte (`roles/system/tasks/aurutils.yml`), so installing the file into `/var/lib/pacman/sync/` under pacman's lock does the same as `-Sy` without touching the network or other repos.
- At home `pet-power-plant.local` answers over mDNS; `pet-power-plant` resolves through MagicDNS to its tailnet address. A dead address costs `curl --connect-timeout 3` three seconds.
- `ufw` is active on pet-power-plant, yet a test server on port 8199 was reachable from the LAN.
- `http://connectivitycheck.gstatic.com/generate_204` answers 204 with an empty body.

## Review Focus

1. A captive portal answers every request with 200 and a login page. No file from it may enter the repo, and pacman must keep working. (Tasks 2, 6)
2. The machine loses power, or the disk fills, part way through a fetch. The local repo must stay usable and the next fetch must recover. (Task 2)
3. A machine that converged with `[gatherd-aur]` upgrades to this. It must end with one repo, no lost packages and no downgrade. (Task 5)
4. The human is running `pacman` or `arch-update` when the timer fires. Neither may fail or corrupt the other. (Tasks 2, 6)
5. The served port is reached from a public IPv6 address. It must refuse. (Task 1)

## Files

| File | Responsibility |
|---|---|
| `fleet/serve`, `fleet/gatherd-fleet-serve.service` | Read-only HTTP server for the published repo |
| `tests/vm-converge` | Unattended VM converge, with named scenarios |
| `scripts/gatherd-fetch-fleet` | Verify, download, and maintain the local repo |
| `scripts/gatherd-install-fleet` | Install wanted packages one by one, report what is missing |
| `scripts/gatherd-retry-rest` | Decide whether REST is worth starting again |
| `scripts/gatherd-build-locally` | The explicit way out when nothing is reachable |
| `scripts/gatherd_playbooks.py` | The playbook walk, moved out of `gatherd-check-aur-deps` |
| `scripts/gatherd-check-no-builds` | Gate: no playbook builds a package |
| `roles/system/tasks/fleet_repo.yml` | CORE: key, empty repo, `pacman.conf` |
| `roles/system/tasks/fleet_packages.yml` | REST: fetch and install |
| `roles/system/tasks/fleet_migration.yml` | Retire `[gatherd-aur]` |
| `services/system/gatherd-{retry,fetch-fleet}.{service,timer}` | Retry, and daily fetch |

---

### Task 1: Serve the repo, and test in a VM

**Files:** Create `fleet/serve`, `fleet/gatherd-fleet-serve.service`, `tests/fleet-serve`, `tests/vm-converge`. Modify `fleet/install`, `fleet/vm.sh`, `tests/gates`.

**Interfaces:**
- Produces: `fleet/serve [--port 8737] [--bind ADDR] <dir>`. GET and HEAD of `manifest.asc`, `*.pkg.tar.zst` and `*.pkg.tar.zst.sig` directly in `<dir>`; everything else is 404, no listings. Clients outside `127.0.0.0/8`, `::1`, `10/8`, `172.16/12`, `192.168/16`, `100.64/10`, `169.254/16`, `fe80::/10`, `fc00::/7` get 403.
- Produces: `tests/vm-converge <scenario>`, run on a machine with KVM and a published repo. Exit 0 if every assertion holds. It keeps a prepared base image in `$DIR/images/gatherd-base.qcow2`, rebuilt when `tests/base-manifest.txt` changes or it is 14 days old. Each scenario boots an overlay of it.
- `vm.sh` gains `VM_EXTRA` (array of extra QEMU arguments) and `vm_snapshot <file>`, which powers off and flattens the overlay.

- [ ] **Step 1: Write `tests/fleet-serve`:** a package file downloads intact; `/`, `/../x`, `/%2e%2e/x`, a subdirectory and `results.json` are 404; a symlink out of the directory is 404; POST is refused; the client check is a function tested directly with `2600:4040::1` and `8.8.8.8` refused, and `192.168.1.5`, `100.68.125.6`, `::ffff:192.168.1.5` and `fe80::1` allowed; an interrupted client does not stop the server.
- [ ] **Step 2:** Run it, watch it fail, implement, run it. Expected: 0 failed. Add to `tests/gates`.
- [ ] **Step 3:** Unit `gatherd-fleet-serve.service`: `Restart=on-failure`, `ProtectSystem=strict`, `ProtectHome=read-only`, `WantedBy=default.target`. `fleet/install` links and enables it. Install on pet-power-plant. From this laptop, `curl http://pet-power-plant.local:8737/manifest.asc` and `curl http://pet-power-plant:8737/manifest.asc` both return the manifest. If `ufw` blocks it, stop and ask the human for the one `sudo ufw allow` rule.
- [ ] **Step 4: Write `tests/vm-converge`** with one scenario, `baseline`: today's `site-core.yml` and `site-async.yml`, checkout owned by root, then the two health assertions from `tests/test`, then a second run with `changed=0` in both recaps. Move the shared assertions to `tests/lib/converge-assertions.sh` and have `tests/test` use it.
- [ ] **Step 5:** Run `baseline` on pet-power-plant. Expected: pass. A failure that is only true of a VM is skipped by an explicit fact, never by loosening the assertion. Compare with the baseline above, and add the bytes received.
- [ ] **Step 6: Commit** "Serve the fleet repo, and converge a VM without a human".

### Task 2: Fetch and verify

**Files:** Create `scripts/gatherd-fetch-fleet`, `tests/fetch-fleet`.

**Interfaces:**
- Produces: `gatherd-fetch-fleet [--want NAME...] [--check] [--stick DIR]`, run as root.
  - With `--want`, those names are added to `/var/cache/gatherd-fleet/wanted`. Every run fetches the current version of every wanted name.
  - `--check`: contact sources only. Prints `<source> <built_at>` and exits 0 if one has a valid manifest, 3 if none.
  - Exit 0 all wanted packages present, 3 some missing (names on stdout, one per line, reasons on stderr), 1 could not run.
- Sources, in `/etc/gatherd/fleet-sources`, one URL a line: `http://pet-power-plant.local:8737`, `http://pet-power-plant:8737`. `--stick DIR` adds `file://DIR/fleet` in front.
- Overridable for tests: `GATHERD_FLEET_CACHE`, `GATHERD_FLEET_SOURCES`, `GATHERD_FLEET_KEYRING`, `GATHERD_PACMAN_DB`.

**Behaviour:**
- The rules in spec §5.1, steps 1 to 4. Manifest: connect timeout 3s, total 15s, size cap 4 MB. Packages: resumed with range-free restart, stalled below 1 KB/s for 60s counts as failed.
- A manifest older than the last accepted one is refused, unless it comes from the stick and nothing has been accepted yet. The accepted one is kept as `manifest.asc`.
- Download to `<name>.part`, check size and SHA-256 from the manifest, fetch the `.sig`, verify it with `gpgv`, fsync, rename.
- Rebuild the database from the files on disk with `repo-add` into a temporary name, rename it over the old one, then install it into `/var/lib/pacman/sync/gatherd-fleet.db`. Hold `/run/gatherd-fleet.lock` throughout. For the last step, create pacman's own `db.lck` exclusively, wait up to 10 minutes for it if held, and remove it only if this process made it.
- Delete a superseded file only after that step succeeded.
- A wanted name the manifest does not have is reported missing, and dropped from `wanted` only if it is also not installed.

- [ ] **Step 1: Write `tests/fetch-fleet`** with a scratch key, real small packages and `fleet/serve` as the source. Assertions:
  - a wanted package arrives, `pacman -Sp` against a scratch config finds it, and `pacman -Sw` accepts its signature
  - a source answering 200 with HTML for everything: exit 3, repo byte-identical, no `.part` left
  - HTML for the manifest from source 1, a good source 2: succeeds from source 2
  - a tampered manifest, a tampered package, a truncated package, a missing `.sig`: that package only is missing
  - an older manifest is refused; `--check` prints its date and exits 0 or 3
  - killed after download but before the database step: next run finishes without downloading again
  - disk full (a small tmpfs under `unshare -rm`): exit 3, old packages still installable
  - `db.lck` held by another process: waits, then succeeds; the holder's lock is never removed
  - a new version replaces the old, and the old file is gone only after the sync copy names the new one
  - two copies at once: one waits, both exit 0
- [ ] **Step 2:** Run, fail, implement in Python, pass. Add to `tests/gates`.
- [ ] **Step 3: Commit** "Fetch signed fleet packages into a local repo".

### Task 3: CORE sets up the repo

**Files:** Create `roles/system/tasks/fleet_repo.yml`. Modify `roles/system/tasks/core.yml`, `group_vars/all/main.yml`, `tests/lib/converge-assertions.sh`.

- [ ] **Step 1: Add assertions** to the shared file: after CORE alone with no network, `pacman-conf --repo gatherd-fleet` shows the server and `SigLevel` above; `pacman -Sp bash` works; `pacman-key --list-keys F00BD7F3B39D773ACF4D8C9EA219FE22522A3274` succeeds. Add a `core-offline` scenario to `tests/vm-converge` that runs CORE with the VM's network link down.
- [ ] **Step 2:** Run `core-offline`. Expected: these fail.
- [ ] **Step 3: Implement,** in this order: directory `/var/cache/gatherd-fleet` (root, 0755); empty database with `repo-add` if none; copy it to the sync directory if that has none; key with `pacman-key --add` and `--lsign-key`, skipped when already trusted; `/etc/gatherd/fleet-sources`; the `pacman.conf` block, last, so the repo is never registered before it can be read.
- [ ] **Step 4:** Run `core-offline` twice in one VM. Expected: pass, and `changed=0` the second time. **Commit** "Register the fleet repo during CORE, offline".

### Task 4: REST installs from the fleet

**Files:** Create `scripts/gatherd-install-fleet`, `tests/install-fleet`, `roles/system/tasks/fleet_packages.yml`. Modify `site-async.yml`, `roles/system/tasks/rest.yml`, `roles/hardware/tasks/*.yml`, `roles/aur/tasks/*.yml`, `roles/desktop/tasks/rest.yml`, `MIGRATIONS.md`.

**Interfaces:**
- `gatherd-install-fleet NAME...`, as root: runs `gatherd-fetch-fleet --want`, then `pacman -S --noconfirm NAME` for each name not installed, one transaction each. Prints one line of JSON: `{"installed": [], "present": [], "missing": [], "failed": []}`. Exit 0 whenever it could run. It never upgrades or downgrades an installed package.
- `fleet_packages.yml` computes the wanted names from the `aur_*` and `vendored*` vars and today's conditions, runs the script, and sets the fact `fleet_absent`, the union of `missing` and `failed`.
- Every task that configures a fleet package gets `when: '<package>' not in fleet_absent`.

**New order in `site-async.yml`,** each a tier with its own rescue:
1. system, official packages only (`aurutils.yml` and `vendored.yml` no longer included)
2. hardware, official packages only; `broadcom_wl.yml` first
3. dotfiles, `claude_code`, tailscale operator
4. slow system packages
5. fleet packages
6. configuration of fleet packages: ambient light, fan control, FaceTime camera, fingerprint, autofs and the NFS client, Timeshift hook, PIA, KOReader, Mavernix
7. desktop

A last tier fails when `fleet_absent` is not empty, naming the packages, so `async-complete` is not written.

- [ ] **Step 1: Write `tests/install-fleet`** with stub `pacman` and `gatherd-fetch-fleet`: one package failing leaves the others installed; an installed older or newer version is left alone; nothing reachable gives every name in `missing` and exit 0; output is valid JSON even when pacman is noisy.
- [ ] **Step 2: Add scenarios** to `tests/vm-converge`:
  - `home`: sources point at `http://10.0.2.2:8737`. Everything installs; `makepkg`, `aur` and `cargo` never run (replaced by scripts that record the call); second run `changed=0`.
  - `unreachable`: sources point at a closed port. The run fails naming only fleet packages; `tailscaled` is active and `tailscale status --json` says `NeedsLogin`; every official package is installed; login still works.
  - `portal`: every source answers 200 with HTML. Same as `unreachable`, and `pacman -Syu` works afterwards.
- [ ] **Step 3:** Run them. Expected: fail. Implement. Run them, and `tests/gates` and `ansible-lint`. Expected: pass.
- [ ] **Step 4: Commit** "Install AUR and vendored packages from the fleet repo".

### Task 5: Retire local builds

**Files:** Create `scripts/gatherd_playbooks.py`, `scripts/gatherd-check-no-builds`, `tests/check-no-builds`, `scripts/gatherd-build-locally`, `tests/build-locally`, `roles/system/tasks/fleet_migration.yml`. Delete `scripts/gatherd-check-aur-deps`, `scripts/gatherd-assert-aur-deps`, their tests, `tasks/assert_aur_deps.yml`, `roles/system/tasks/aurutils.yml`, `roles/system/tasks/vendored.yml`. Modify `scripts/gatherd-{check-fleet-packages,assert-packages-declared,assert-sonames,check-electron,check-package-tiers,post-setup-notes}`, `group_vars/all/main.yml`, `CLAUDE.md`, `MIGRATIONS.md`, `tests/gates`.

**Decisions:**
- The two dependency gates go. pacman resolves a prebuilt package's dependencies on the machine, and the builder may install what makepkg asks for. What still needs declaring by hand is a library a package links to and does not declare, and `gatherd-assert-sonames` in the builder catches that.
- The walk moves to `gatherd_playbooks.py` with its names unchanged: `load`, `visit`, `names_from`, `ENTRY_POINTS`, `CannotRun`.
- `gatherd-check-no-builds` fails on any task that runs `aur`, `makepkg` or `cargo`, in any spelling the walk can see, and on `aur_sync_command` or `aur_build_command` anywhere outside `fleet/`.
- `gatherd-check-fleet-packages` now also fails if a `{{ aur_* }}` or `{{ vendored* }}` name is installed by any task other than `fleet_packages.yml`.
- Packages leave `rest_packages` when their only stated reason is building an AUR package: `rust`, `go`, `cmake`, `meson`, `scdoc`, `rpcsvc-proto`, `glib2-devel`, `pam_wrapper`, `python-dbusmock`, `linux-api-headers`, `pacutils`, `perl-json-xs`, and any other that a check of `pacman -Si` for each fleet package shows is not a runtime dependency. `base-devel` stays while DKMS or `gatherd-build-locally` need it. Nothing is uninstalled from existing machines; `gatherd-assert-packages-declared` will list them for the human.
- `gatherd-build-locally NAME`, as the user: clones from the AUR or copies `packaging/NAME`, runs `makepkg -si`. Refuses without a terminal, so no converge can call it.
- Migration: remove the `[gatherd-aur]` block, its sync database, `/var/cache/gatherd-aur`, and `~/.cache/aurutils`. Each gets a `MIGRATIONS.md` entry. It runs only after `fleet_packages.yml` succeeded with nothing absent, so a machine never loses its only copy.

- [ ] **Step 1: Write the tests.** `check-no-builds`: the real tree passes; each spelling (`command`, `shell`, `argv`, `script`) of each tool fails and is named. `build-locally`: refuses without a tty; uses `packaging/` when it is there. `vm-converge migrate`: start from a machine converged with the commit before this branch, converge with this one; `[gatherd-aur]` is gone, every package is still installed at the same or a newer version, `pacman -Syu` works, and 1.9 GB or more of disk came back.
- [ ] **Step 2:** Run, fail, implement, pass. Then rerun `home`.
- [ ] **Step 3:** Change the builder's guest to run without the removed declarations, and run one full build on pet-power-plant from this branch in a scratch directory. Expected: 44 published, 0 failed.
- [ ] **Step 4:** Rewrite `CLAUDE.md`'s "AUR dependencies" section to describe what is true now. **Commit** "Stop building packages on the machines being configured".

### Task 6: Portals, retries and upgrades

**Files:** Create `scripts/gatherd-retry-rest`, `tests/retry-rest`, `services/system/gatherd-{retry,fetch-fleet}.{service,timer}`. Modify `scripts/gatherd-await-and-run`, `tests/await-and-run`, `scripts/gatherd-prompt-captiveportal`, `postinstall`, `roles/system/tasks/rest.yml`, `scripts/gatherd-post-setup-notes`, `README.md`, `plans/TODO.md`.

**Behaviour:**
- `gatherd-await-and-run`: when REST is owed, wait until the check URL answers exactly 204 with no body, for at most 10 minutes; then stamp finished and exit 1, so the session is released and the timer takes over. A converged machine never waits.
- `gatherd-retry-rest`, every minute from `gatherd-retry.timer`: exit if `async-complete` is current, if REST is running, or if CORE has not completed. Otherwise compute a state string from "really online" and the `built_at` that `gatherd-fetch-fleet --check` reports. If online, and the state differs from the one at the last attempt, start `gatherd-async.service`. A run that keeps failing for its own reasons is therefore not repeated until something changes. After a retry succeeds, notify the user to log out and in.
- `gatherd-fetch-fleet.timer`: daily, `RandomizedDelaySec=1h`, `Persistent=true`.
- `postinstall` installs `firefox`, and `broadcom-wl-dkms` when `lspci -n` matches the same ids `machine_facts` uses for `has_broadcom_wl`. Neither may abort `postinstall`.
- "Remove firefox" moves after the fleet tier, `when: 'helium-browser-bin' not in fleet_absent`.
- The portal watcher opens `firefox --new-window http://ping.archlinux.org/nm-check.txt` when `captive-browser` is missing, and closes only a Firefox it started.
- Post-setup notes: when 1Password is not installed, Tailscale comes first and says to type the password. New section listing absent fleet packages and `gatherd-build-locally`. A line when the manifest is over 7 days old.

- [ ] **Step 1: Write the tests.** `await-and-run`: a 200 page does not count as online; a 204 does; the bound expires, stamps and exits 1; a converged machine makes no request. `retry-rest`: each exit condition; same state twice starts REST once; a new `built_at` starts it again. `post-setup-notes`: the two orders, the absent list, the stale line. `vm-converge recover`: start as `unreachable`, then open the port; within 3 minutes REST runs by itself, completes, removes Firefox and disables nothing it should not.
- [ ] **Step 2:** Run, fail, implement, pass.
- [ ] **Step 3:** Check that `arch-update` offers a fleet upgrade: in the `home` VM, publish a higher `pkgrel` of one small package to a scratch source, run the daily fetch, and look for it in `checkupdates`.
- [ ] **Step 4:** Verify lines: `Repaved away from home without a stick: Firefox opened the portal page and Apple's Tailscale sign-in, and the fleet packages arrived by themselves afterwards.` and `On a Broadcom Mac, WiFi works at first boot.` Delete the TODO's "Travel-repave behind a captive portal" and the user-writable-cache item. **Commit** "Recover from portals and unreachable sources without a human".

### Task 7: Every scenario, then ship

- [ ] **Step 1:** Run `baseline` against the old commit and `home`, `unreachable`, `portal`, `core-offline`, `migrate`, `recover` against this branch. Record REST's CPU time, memory peak and bytes received for `home` beside the "before" numbers.
- [ ] **Step 2:** Final review, fixes, merge, push. The builder follows `main` the same night.
- [ ] **Step 3 (human, not blocking):** converge this laptop: `sudo git -C /usr/local/lib/gatherd pull && sudo systemctl start gatherd-async.service`.
