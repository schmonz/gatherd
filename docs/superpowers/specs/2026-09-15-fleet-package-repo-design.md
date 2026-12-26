# Fleet Package Repository — Design

**Type:** New subsystem. Builds AUR and vendored packages once, for every
machine, and delivers them by USB stick, home network or Tailscale through one
install path.

**Date:** 2026-09-15, rewritten 2026-12-25
**Status:** For review. Not implemented.
**Supersedes:** Task 5 (offline USB cache) of
`plans/2026-06-29-robust-convergence.md`. Task 4 (real connectivity) stays there
and is part of step 2 of §8.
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
80 minutes with nothing going wrong. The base install before it is another 891
packages, 1.69 GiB at current sizes. This is why the stick exists.

**Upgrades.** Nothing upgrades AUR packages except a converge, and a converge
only runs when gatherd's HEAD moves. On 2026-11-16, 15 were out of date.

**Disk.** Nothing prunes `/var/cache/gatherd-aur`. On atm-card it is 8.4G, for
1.98 GiB of current packages.

## 2. Goals

- No converge builds an AUR or vendored package. A human can still ask for one
  (§5.5).
- With a stick, a repave needs only a trickle of network: package databases,
  whatever changed since the stick was written, and the small direct downloads.
- Without a stick, a hotel repave still finishes, slowly, once a human has
  signed in to Tailscale.
- An unreachable fleet repo costs the packages it holds and nothing else.
- Tailscale's setup and sign-in stay exactly as they are. No stored join
  credential.

**Not a goal yet: a repave with no network at all.** The EndeavourOS install is
the online one, and `postinstall` then fetches the Sway setup script, clones
gatherd and runs `pacman -Syu`, all before gatherd exists. Closing that belongs
to `plans/2026-06-29-arch-bootstrap-migration.md`, which owns the installer.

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

An unchanged version still has to be rebuilt when a library it links against
changes, or every machine gets the same broken package. Before publishing, the
builder installs the set in the VM and runs the `gatherd-assert-sonames` check on
it. A package that fails is rebuilt, and held back if it still fails. A rebuild
raises `pkgrel` (`-1` becomes `-1.1`), because pacman and the stick both compare
versions, and would otherwise keep the broken one. Packages tied to another
package's exact build, as Mavernix's plugins are to Wayfire's, are rebuilt
whenever that package changes.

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
- The host signs every package and the manifest. The public key ships in the
  gatherd repo and CORE installs it.
- pacman checks each package's signature (`SigLevel = PackageRequired
  DatabaseOptional`). The database is made on the machine, by root, so it is not
  signed.
- A signature proves a package came from this builder. It does not prove the
  AUR package was honest. That risk is unchanged.
- The repo contains proprietary software (1Password, Zoom, Slack), so it is
  never public. It is served read-only, on the home network and the tailnet
  only.

## 5. Delivery

### 5.1 gatherd fetches, pacman only reads a local directory

`[gatherd-fleet]` has one server, `file:///var/cache/gatherd-fleet`. CORE creates
it, root-owned, with an empty database. `gatherd-fetch-fleet` fills it:

1. Ask each source for its signed manifest: the stick, pet-power-plant on the
   home network, pet-power-plant over Tailscale. Short timeouts. A manifest that
   does not verify counts as no answer, so a captive portal's login page is
   never mistaken for a repo.
2. During a repave with a stick, use the stick's manifest, even if the network
   has a newer one. Otherwise use the newest, and fall back to the stick's
   version of a package whose download fails.
3. Download only the packages this machine wants and does not have. Check each
   against the hash in the manifest and its signature.
4. `repo-add` what arrived, then bring pacman's own copy of the database up to
   date. Delete a superseded package only once that copy no longer names it.

Step 4 matters because pacman reads its own copy, not the repo's.
`roles/system/tasks/aurutils.yml` records what a missing or stale copy does today,
and its repair logic moves here. The whole sequence holds a lock, and waits for
any running pacman, so the timer and a converge cannot interleave.

The local database therefore never names a package that is not on disk. That
matters because pacman treats a broken repo as everyone's problem. Measured with
pacman 7.1.0 in scratch configs: `-Sy` exits 1 for all repos when one repo's only
server is a missing directory, or when a server answers with an HTML page. When a
database lists an upgrade whose file is unreachable, `-Syu` upgrades nothing.
Listing the stick and network as pacman servers directly was rejected for these
reasons. Also measured: an empty unsigned local database refreshes with exit 0, a
signed package installs from such a repo's directory, and an unsigned one is
refused.

### 5.2 The stick

One command on pet-power-plant writes it:

- the fleet packages and their signed manifest
- every official package gatherd installs, base system included, as a pacman
  cache, and what each should hash to
- the browser extension REST downloads, which is signed

Official packages are used as an extra pacman `CacheDir`, not as a repo. pacman
still reads current databases from the network, takes a file from the stick when
its version is current, and downloads only what has changed. The stick can be
old without causing a partial upgrade. pacman is shown links to the packages that
still hash right, because one that has gone bad aborts its whole transaction.

**Nothing on it is trusted for being on it.** Anybody can label a stick `GATHERD`,
and root would use it. Everything it carries is signed and checked by the code
that checks downloads. It carries no git repositories: an earlier draft had
mirrors of the dotfiles and of gatherd itself, under 10 MB, and review showed two
ways they gave root to whoever made the stick. Those come from the network.

It is about 5 GiB. Hardware-gated packages are included. It is worth rewriting
just before a trip: the older it is, the more official packages have moved on and
must be downloaded.

The filesystem must be ext4, labelled `GATHERD`. Package filenames can contain a
colon (`waterfox-bin-1:6.7.10-1`), which FAT and exFAT do not allow. On a Ventoy
stick this means a separate partition.

It holds no secrets. The vault stays encrypted and its password stays memorized.

### 5.3 REST's order

Fleet packages are installed today in the middle of the system, hardware, aur,
thinkfan and slow tiers, and a failure skips the rest of its tier. In
`roles/system/tasks/rest.yml` the vendored build comes before "Start
tailscaled", so a missing package would stop the Tailscale sign-in that is
needed to fetch it.

All fleet installs therefore move to tiers of their own, after everything that
needs only official packages. Each fleet
package installs independently, so one that is missing costs only itself and the
tasks that configure it.

### 5.4 No stick, away from home

1. REST waits for real connectivity, then installs everything from the official
   repos and starts tailscaled. Each missing fleet package counts as a failed
   tier, so `async-complete` is not written and the next start really runs.
2. The run ends, so the session barrier releases (`gatherd-await-async` already
   releases on a failed run) and the Tailscale sign-in page opens.
3. The human signs in to Apple and Tailscale, in Firefox (§9).
4. While `async-complete` is missing, a small timer retries REST when something
   has changed: connectivity became real, or a package source started answering.
   This also covers a run that died halfway behind a portal. It turns itself off
   once REST completes.
5. When that run finishes, a notification asks the human to log out and in.
   Session helpers start once per login, so the ones whose packages were missing
   (1Password, PIA, trays, the polkit agent) need a new session.

The post-setup notes say to set up 1Password before Tailscale. On this path
1Password is one of the missing packages, so the notes must reverse the order and
say to type the password.

"Real connectivity" means the check URL answers 204 with no body. The sketch in
`robust-convergence` Task 4 accepts any successful answer, which a portal's own
login page satisfies.

### 5.5 If nothing is reachable

REST finishes everything else and lists what is missing in the post-setup notes.
It never builds locally by itself. `gatherd-build-locally <package>` does it on
request, so pet-power-plant being off is slow rather than fatal.

### 5.6 Macs whose WiFi needs a driver

On a Mac with `has_broadcom_wl` hardware, REST installs the WiFi driver over the
network that the driver provides. No ordering inside REST fixes that. The live
installer does have working WiFi, so `postinstall` detects the card and installs
`broadcom-wl-dkms` then. REST's existing task stays as the check that `wl`
claimed the card.

## 6. Upgrades

A daily timer runs `gatherd-fetch-fleet`. New versions land in the local repo,
where `arch-update` should offer them beside official upgrades. To be verified.
Away from home without Tailscale nothing new arrives, and official upgrades carry
on unaffected. The post-setup notes warn when the manifest is over a week old,
which is also how a broken builder gets noticed.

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
2. **Home and Tailscale delivery:** (`plans/2026-12-25-fleet-delivery.md`) `gatherd-fetch-fleet`, REST's new order,
   Firefox and the WiFi driver in `postinstall`, the real-connectivity check
   (`robust-convergence` Task 4), the retry timer, the gate. This is the step
   that fixes the load.
3. **The stick:** `plans/2026-12-25-fleet-stick.md`.
4. **Inventory and budget:** `plans/2026-12-25-converge-budget.md`. Independent,
   any time after step 2.

The Arch installer (`plans/2026-06-29-arch-bootstrap-migration.md`) follows the
stick, so that it can use the stick for the base install. Artix follows that.

## 9. The browser on a fresh machine

The base image has no browser (`scripts/gatherd-prompt-captiveportal` records
the measurement), and Helium, Waterfox and captive-browser are all fleet
packages. A fresh machine needs one twice: to clear a captive portal before REST
can download anything, and to sign in to Tailscale.

So `postinstall` installs `firefox` from `[extra]` (88 MiB), while the installer
still has a network. The captive-portal watcher opens Firefox when
captive-browser is missing. REST's existing "Remove firefox" task runs only once
Helium is installed. `xdg-open` already falls back to Firefox when the default,
`helium.desktop`, is absent (tested 2026-12-25 with stub desktop files). Opening the sign-in link on a phone was rejected: it breaks
travel-repave's "one machine" rule.

## 10. To measure before relying on it

- That pacman uses a file from a second, read-only `CacheDir` instead of
  downloading it.
- Whether a stick mounts before REST on real hardware.
- Whether Arch's cloud image boots under pet-power-plant's QEMU unattended.
- What address pet-power-plant has on the tailnet that is stable enough to
  write into gatherd.
- Whether the DKMS build for `wl` succeeds inside the installer's chroot, where
  the running kernel is the ISO's.
- Whether Firefox gets through Apple's sign-in to Tailscale on a fresh machine.

## 11. Settled

- 2026-09-15: x86_64 only. Paths stay per-architecture.
- 2026-12-25: the builder is a VM on pet-power-plant, not CI.
- 2026-12-25: stick, then home network, then Tailscale after a manual sign-in.
- 2026-12-25: gatherd does not automate joining Tailscale.
- 2026-12-25: Firefox, not a phone, for the stick-less sign-in.
- 2026-12-25: after adversarial reviews by Claude and Codex, pacman reads only a local directory,
  fleet installs get their own tiers, and Firefox arrives in `postinstall`.
- Splitting `async-complete` so the session starts before the slow tiers (§3.6
  of the first draft) is dropped from this spec. Revisit it if REST is still
  slow once nothing builds.
