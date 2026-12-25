# Fleet Package Repository — Design

**Type:** New subsystem. Builds AUR and vendored packages once, for every
machine, and delivers them by USB stick, home network or Tailscale through one
install path.

**Date:** 2026-09-15, rewritten 2026-12-25
**Status:** For review. Not implemented.
**Supersedes:** Task 5 (offline USB cache) of
`plans/2026-06-29-robust-convergence.md`. Task 4 (real connectivity) stays there
and is step 4 of §8.
**Related:** `specs/2026-06-29-travel-repave-design.md` (D1, D2, D3, D9),
`specs/2026-09-07-first-login-cohort-design.md` (the session barrier),
`plans/TODO.md` "gatherd must not have big, slow, resource-intensive steps".

---

## 1. Problem

gatherd is for small old machines, and it makes each of them build every AUR
package itself. It is also meant to repave a machine from a hotel, and it
cannot.

**Load.** Measured on two converges:

| | squirrel-zapper repave, 2026-09-14 | atm-card re-converge, 2026-12-23 |
|---|---|---|
| Wall time | 23m49s | 9m06s |
| CPU time | 39m59s | 13m26s |
| Memory peak | 6.1G of 7G, touched swap | 10.7G |

In the second, the tasks that build packages took 419 of 543 seconds, 77%. Two
of squirrel-zapper's were real compiles (`arch-update` ~4 min, `nowayprompt`
~3 min). The rest download a vendor binary, unpack it and compress it again.

**Bytes.** The packages gatherd declares, resolved with `pacman -Sp` against an
empty local database, minus `tests/base-manifest.txt`: 540 packages, 2.77 GiB.
1.98 GiB of that is 34 AUR and vendored packages. Hardware-gated packages and
four AUR packages not built here yet are not counted. At 5 Mbit/s that is about
80 minutes with nothing going wrong. This is why the stick exists.

**Upgrades.** Nothing upgrades AUR packages except a converge, and a converge
only runs when gatherd's HEAD moves. On 2026-11-16, 15 were out of date.

**Disk.** Nothing prunes `/var/cache/gatherd-aur`. On atm-card it is 8.4G, for
1.98 GiB of current packages.

## 2. Goals

- No machine being configured builds an AUR or vendored package.
- A stick is enough to repave with no network at all.
- Without a stick, a hotel repave still finishes, slowly, once a human has
  signed in to Tailscale.
- An unreachable fleet repo costs the packages it holds and nothing else.
- Tailscale's setup and sign-in stay exactly as they are. No stored join
  credential.

## 3. Building

**Host:** pet-power-plant (i7-8700B, 12 threads, 62G RAM, 360G free, KVM and QEMU
present). It runs Mint, so builds happen in an Arch VM.

**VM:** the QEMU, SSH and throwaway-overlay pattern from `tests/test`, factored
out so both use it, with more than its 4G and 2 CPUs. The base should be Arch's
published cloud image rather than `tests/create-base`, which needs a human to
click through Calamares.

**A run,** nightly and on demand:

1. Start the VM on a fresh overlay and update it.
2. Check out gatherd's `main`. Read the package lists from it.
3. Copy in the current repo, then `aur sync` and `aur build` into it. Only
   changed versions build.
4. Copy the results out and power the VM off.
5. On the host: sign, publish, write the manifest, and prune to two versions of
   each package.

A package that fails to build keeps its previous version, and the manifest says
so. One failure never blocks the others.

**What gets built** is every AUR and vendored package any task can install. That
includes the ones named inline in hardware-gated tasks today (`thinkfan`,
`mbpfan`, `clight`, `facetimehd-dkms`, the fingerprint set). Those names move
into `*_packages` vars so one list serves the builder, the stick and the
playbook.

DKMS modules are still compiled on the machine, against its own kernel. They
are small, and they cannot be prebuilt.

## 4. Trust

AUR build scripts are untrusted code. Today they run as the desktop user, on
every machine. Here they run in a VM that holds no credentials and is thrown
away.

- The signing key lives on the host and never enters the VM.
- The host signs packages and the database. Machines use
  `SigLevel = Required`. The public key ships in the gatherd repo and CORE
  installs it.
- A signature proves a package came from this builder. It does not prove the
  AUR package was honest. That risk is unchanged.
- The repo contains proprietary software (1Password, Zoom, Slack), so it is
  never public. It is served read-only, on the home network and the tailnet
  only.

## 5. Delivery

### 5.1 One repo, several servers

`pacman.conf` gets one `[gatherd-fleet]` repo whose servers are tried in order:

1. the stick
2. pet-power-plant on the home network
3. pet-power-plant over Tailscale
4. a local directory that always exists, holding the last database fetched

The fourth is required. Measured 2026-12-25 with pacman 7.1.0, with scratch
configs and databases: when a repo's only server is a missing `file://`
directory, `pacman -Sy` exits 1 with "failed to synchronize all databases". When
a second, working server follows it, `-Sy` prints an error for the first and
exits 0. Without a server that always answers, an unplugged stick would break
every pacman operation on the machine.

### 5.2 The stick

One command on pet-power-plant writes it:

- the fleet repo
- the official packages gatherd needs beyond the base install, with a snapshot
  of the official databases they came from, so versions agree with each other
- the Ansible collections, the dotfiles repo, and the handful of files REST
  downloads directly (web app icons, Vencord, git-built drivers)
- a manifest: gatherd's HEAD, the build date, and every package version

It is about 3 GiB. Hardware-gated packages are included, above all
`broadcom-wl-dkms` and what it needs to compile. A MacBook Air has no Ethernet
port, so without the stick it cannot download the driver for its own WiFi.

The filesystem must be ext4, labelled `GATHERD`. Package filenames can contain
a colon (`waterfox-bin-1:6.7.10-1`), which FAT and exFAT do not allow. On a
Ventoy stick this means a separate partition.

It holds no secrets. The vault stays encrypted and its password stays memorized.

### 5.3 No stick, away from home

1. REST installs everything from the official repos, `tailscale` included. The
   fleet packages are recorded as "not available yet", one failed tier.
2. The run ends, so the session barrier releases and the Tailscale sign-in page
   opens. `gatherd-await-async` already releases on a failed run.
3. The human signs in to Apple and Tailscale.
4. While fleet packages are missing, a small timer checks whether the repo is
   reachable. When it is, it starts `gatherd-async.service` again. The timer
   turns itself off once nothing is missing.

**This needs a browser that can handle Apple's sign-in.** Helium and Waterfox
both come from the fleet repo, which leaves NetSurf, so REST installs Firefox
first. See §9.

### 5.4 If nothing is reachable

REST finishes everything else and lists what is missing in the post-setup notes.
It never builds locally by itself. `gatherd-build-locally <package>` does it on
request, so pet-power-plant being off is slow rather than fatal.

## 6. Upgrades

To pacman, `[gatherd-fleet]` is an ordinary repo, so `arch-update` should offer
AUR upgrades beside official ones. To be verified. The builder's nightly run is
what keeps them fresh. The post-setup notes warn when the manifest is over a
week old, which is also how a broken builder gets noticed.

## 7. Keeping the load down

- **Gate:** once migrated, no task reachable from a playbook may run `aur sync`,
  `aur build` or `makepkg`. A new check enforces it, and
  `gatherd-check-aur-deps` moves to guarding the builder.
- **Budget:** `tests/test` records REST's CPU time and memory peak and fails
  above a limit, set from the first run after migration.
- **Toolchains:** `rust`, `go`, `cmake`, `meson` and similar build dependencies
  leave the machines wherever nothing else wants them.
- **Inventory:** what is still heavy after this is measured on the weakest
  machine, the T60 or the MacBook Air, and each item is dropped, prebuilt or
  made opt-in.
- **Migration:** machines drop `[gatherd-aur]` and its cache, with entries in
  `MIGRATIONS.md`.

## 8. Order

Each step is useful alone and gets its own plan.

1. **Builder:** VM, nightly run, signing, manifest.
2. **Home and Tailscale delivery:** the repo in `pacman.conf`, REST installing
   from it, the retry timer, the gate. This is the step that fixes the load.
3. **The stick.**
4. **Real connectivity:** `robust-convergence` Task 4, so REST waits out a
   captive portal instead of failing behind it.
5. **Inventory and budget.**

## 9. The browser for a stick-less sign-in

REST installs `firefox` from `[extra]` (88 MiB), only when it finds the fleet
repo unreachable. It changes nothing about Tailscale and needs no second device.
Opening the sign-in link on a phone was rejected: it breaks travel-repave's "one
machine" rule.

## 10. To measure before relying on it

- How long pacman stalls on a network server that does not answer, as opposed to
  a missing directory. If it is long, REST probes first and lists only the
  servers that answer.
- Whether official databases from the stick, older than the installed base,
  cause partial-upgrade trouble.
- Whether a stick mounts before REST on real hardware.
- Whether Arch's cloud image boots under pet-power-plant's QEMU unattended.
- What address pet-power-plant has on the tailnet that is stable enough to
  write into `pacman.conf`.

## 11. Settled

- 2026-09-15: x86_64 only. Paths stay per-architecture.
- 2026-12-25: the builder is a VM on pet-power-plant, not CI.
- 2026-12-25: stick, then home network, then Tailscale after a manual sign-in.
- 2026-12-25: gatherd does not automate joining Tailscale.
- 2026-12-25: Firefox, not a phone, for the stick-less sign-in.
- Splitting `async-complete` so the session starts before the slow tiers (§3.6
  of the first draft) is dropped from this spec. Revisit it if REST is still
  slow once nothing builds.
