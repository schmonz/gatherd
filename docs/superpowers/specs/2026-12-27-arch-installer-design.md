# gatherd's Own Arch Installer — Design

**Date:** 2026-12-27
**Status:** Approved 2026-12-27. Step 1 is planned in `plans/2026-12-27-bootable-stick.md`.
**Supersedes:** `plans/2026-06-29-arch-bootstrap-migration.md`
**Related:** `specs/2026-06-29-travel-repave-design.md`,
`specs/2026-09-15-fleet-package-repo-design.md`, `plans/2026-06-29-self-naming-hostname.md`

## 1. Intent

Boot a laptop from one USB stick, answer a few questions, walk away, and return to
a gatherd machine. No EndeavourOS, no installer image of our own to maintain, and
no network needed until the desktop is up.

Why now: the packages and the slow work have already moved off the laptops, so the
installer is the last part of a repave that gatherd does not control, and the part
that still needs a good network. It also has to be out of EndeavourOS before a move
to Artix can start.

**Goals**
- One stick, for BIOS and UEFI machines, 1 GB of RAM and up.
- All questions at the start. After that nothing until the disk passphrase at the
  reboot, which cannot be avoided: the disk is encrypted.
- The base install works with no network at all.
- The result behaves like today's install, so gatherd's roles need little change.
- Tested unattended in VMs, and what it installs becomes the base image that
  `tests/vm-converge` converges.

**Non-goals**
- Dual boot, or keeping anything on the disk.
- Secure Boot (it must be off, as today), ARM, RAID.
- WiFi in the installer. You join a network at the desktop, as today.
- Changing machines that are already installed. They keep working as they are.
- Artix itself. This only avoids standing in its way.

**What would make it a failure:** erasing the wrong disk; a machine that cannot
boot; an installer that has to be repaired every time Arch publishes an image.

## 2. What was measured

On pet-power-plant, 2026-12-27, with a throwaway stick image attached to QEMU
as a USB drive:

| | BIOS, 2G | BIOS, 1G | UEFI, 2G |
|---|---|---|---|
| Installer script running, from power-on | 46s | 45s | 49s |

- Arch's `archlinux-2026.12.01-x86_64.iso`, unmodified, boots as a *file* on the
  stick's ext4 partition, through GRUB's `loopback` and the image's own `img_dev=`
  and `img_loop=` parameters.
- `script=/run/archiso/img_dev/gatherd/install` on the kernel command line makes
  that image run our script on the first console by itself. A path works as well as
  a URL.
- The stick is mounted at `/run/archiso/img_dev`, read-only.
- The image has `pacstrap`, `cryptsetup`, `sgdisk`, `mkfs.btrfs` and `grub-install`.
- The EFI partition must be big enough to be real FAT32. At 32 MB it was not, and
  UEFI did not boot from it. At 64 MB it did.
- `official/`, which `fleet/write-stick` already copies, holds all 891 packages in
  `tests/base-manifest.txt`, with Arch's signatures. That is not quite enough: see
  section 4.
- This laptop, as EndeavourOS installed it: GPT; 2G EFI partition at `/boot/efi`;
  LUKS1 with btrfs subvolumes `@ @home @cache @log`; LUKS1 swap a little larger
  than RAM; `/boot` inside the encrypted root, so GRUB asks for the passphrase; a
  keyfile in the initramfs so that it is asked once; dracut; `rd.luks.uuid=` for
  both and `resume=` on the kernel command line.

Not measured: real firmware. The T60 above all has to try the stick itself.

## 3. Approaches

1. **Our own script on the stock Arch image. Chosen.** We write the partitioning,
   encryption, hibernation and boot setup.
2. **The same, with `archinstall` for the disks.** Read, not run, at 4.5: it can
   encrypt a swap partition, but sets up resume only for a swap file, in a function
   nothing calls. It is Arch's alone: it calls `pacstrap`, `arch-chroot` and
   `systemctl`, and Artix's system, world and galaxy repositories do not have it. It
   would be thrown away at the move to Artix. Its config format is less of a worry
   than first thought, since it goes on accepting several older forms.
3. **Copy a finished system image to the disk.** Fastest, but a second way to make a
   machine, beside gatherd. Still open for later if installs feel slow.

## 4. The stick

| Partition | What |
|---|---|
| 1, 1 MB | GRUB for BIOS machines |
| 2, 64 MB, FAT32 | GRUB for UEFI machines |
| 3, the rest, ext4, labelled `GATHERD` | everything `write-stick` writes today, plus the Arch image, the installer, and gatherd |

- The label and the existing contents stay as they are, so `scripts/gatherd-stick`
  and REST go on using the stick unchanged.
- **`fleet/make-stick <device>`** is new and is run once per stick. It partitions
  and formats, so it refuses anything that is not a removable USB disk, shows what
  is on it, and wants the device's name typed back. It needs root.
- **`fleet/write-stick`** still never formats. It also copies the Arch image, once
  its checksum and Arch's signature are verified, the package databases that go
  with `official/`, the installer, and a git bundle of gatherd. An 8 GB stick is
  enough: 1.3 GB of image and about 5 GB of packages.
- **The builder has to collect a little more** for a machine to install offline:
  `ansible`, `firefox`, `amd-ucode` and `vulkan-radeon`, which nothing lists now, and
  the core, extra and multilib databases that the set was resolved with, which it
  throws away now. The set must resolve from those databases plus the fleet's alone,
  without EndeavourOS's repository, and the build checks that it does.
- The builder keeps the current Arch image, and moves to a new one only after the
  installer test has passed with it.

**Trust.** Until now the stick was deliberately trusted with nothing: packages were
verified, and gatherd was never taken from it, because anybody can label a stick
`GATHERD`. That stays true of a stick plugged into a running machine. A stick you
*boot* is different, since whoever made it already controls the install, so the
installer takes gatherd from it. Packages are still checked against Arch's and the
fleet's signatures.

## 5. The installer

`installer/install`, one bash script plus small helpers, with the steps in order.
Everything before step 3 changes nothing on the disk.

1. **Look.** Firmware type, RAM, disks, and that the stick is complete. It stops
   with a plain sentence if something is missing. If the clock is behind the date
   the stick was written, it is set to that, or signatures would look like they come
   from the future.
2. **Ask.** Each has a default where there is a sensible one:
   - which disk, only if there are several; never the stick
   - computer name
   - user name and login password (twice)
   - disk passphrase (twice), always typed as on a US keyboard, and saying so when
     another layout is chosen: GRUB asks for it before any other layout is loaded
   - the vault password, which may be left empty, and spares the question at first
     boot. The Arch image cannot check it, so a wrong one is asked for again then,
     as today
   - then everything on one screen, with the disk's maker, size and what is on it
     now, and the word `erase` to go on
   Time zone, language and keyboard are not asked. They default to those of the
   machine that wrote the stick, and the summary shows them and can change them.
3. **Partition and encrypt.** The layout in section 2, for UEFI. BIOS machines get a
   1 MB GRUB partition instead of the EFI one. Swap is RAM rounded up to a whole
   GiB, plus one.
4. **Install** the base packages with `pacstrap`, from the stick alone, using the
   package databases that came with it. The stick's own `archlinux-keyring` goes into
   the live system first, since the Arch image may be older than the packages. A
   machine whose WiFi needs Broadcom's driver gets that too, and every machine gets
   Firefox, to get past a login page and to sign in to Tailscale.
5. **Set up booting:** `fstab`, `crypttab`, the keyfile, dracut, GRUB, and the
   kernel parameters for specific machines that `postinstall` sets now.
6. **Set up the machine:** name, user, time zone, language, keyboard, the Sway
   starter files, gatherd from the bundle with its remote set to GitHub, the
   first-boot services, and the masked ones, as `postinstall` does now.
7. **Finish:** copy the log to the new system, close everything, and reboot. The
   stick can stay in, and should, so that REST can use it. It would otherwise start
   the installer again on a machine that prefers USB, so its boot menu offers the
   installed disk first whenever it finds a gatherd installation there, and
   "install" only when chosen.

If a step fails it says which, leaves a shell, and keeps the log. Running it again
starts over from the questions.

**First boot** is then as today: CORE runs offline and the greeter comes up; REST
waits for a network. REST's first act on such a machine is to pick mirrors and run a
full `pacman -Syu`, because the base came from the stick and Arch does not support
mixing old and new packages. `postinstall` does both today, inside the installer.

Here it happens in a running session, where replacing the kernel would take away the
modules of the one that is running. So that one upgrade leaves the kernel and its
headers alone. `arch-update` offers them later like any other upgrade, and nothing
reboots by surprise.

## 6. What comes over from EndeavourOS

- **The Sway starter kit** (44 files, 51 packages) is copied into gatherd with its
  licence, at the version in use now. The installer puts it in place unmodified and
  the desktop role patches it exactly as it does today. Merging the two is later work.
- **The base package list** starts as `tests/base-manifest.txt` without
  EndeavourOS's own packages, so that the first version is as close as possible to
  what is known to work. Trimming it is later work. Microcode for both makers is
  installed. For graphics, Mesa and the Intel and AMD Vulkan drivers, on every
  machine. NVIDIA's own drivers are left out, and those cards use nouveau.
- **What only EndeavourOS's repository has** and gatherd relies on is built by the
  fleet: `yay`, which `arch-update` needs, `downgrade`, and the Qogir icons and Arc
  theme that the desktop is configured with. Fleet packages are on the stick, so the
  installer can install them with no network. `yay` moves from `rest_packages` to the
  fleet's list, which has to keep working on machines that have EndeavourOS's.
- **dracut stays**, with our own version of the two pacman hooks `eos-dracut` has.
  Unlike mkinitcpio's `sd-encrypt` it can open both containers without systemd, and
  Artix packages it.
- **The EndeavourOS repository** is not registered on new machines.
- gatherd has to work on both kinds of machine for as long as there are both.

## 7. Testing

**`tests/vm-install`**, on pet-power-plant, makes a stick image with the real
`make-stick` and `write-stick`, boots it as a USB drive, feeds the answers over the
serial console, and checks:
- BIOS and UEFI, each with the VM's network cut off, and one with 1 GB of RAM
- that restarting with the stick still in leads to the new system
- that the new system boots with the passphrase asked once
- that it hibernates and resumes
- that a second disk, with data on it, is untouched
- that a wrong or incomplete stick is refused before anything is erased

The disk it leaves then replaces `tests/lib/make-base.sh` as the base image for
`tests/vm-converge`, so every converge scenario runs on what the installer really
makes, LUKS and btrfs included. For that a test-only step adds the harness's ssh key,
and the harness types the disk passphrase at every boot.

**On hardware:** the stick boots on the T60; then one full install on the X270, once its files are
saved elsewhere.

`postinstall` and the EndeavourOS instructions stay until the installer has done
three real machines, one of them BIOS.

## 8. Order of work

1. `make-stick` and the bootable stick, with a script that only looks and reports.
   Try it on the T60 and the X270.
2. The installer up to a bootable base system, and `tests/vm-install`.
3. The Sway kit, gatherd and first boot; the new base image for `vm-converge`.
4. A real machine; then the documentation.

Each leaves something that works, and can be its own plan.

## 9. Calls made here, to check

- LUKS1 and an encrypted `/boot`, because that is what is proven on these machines.
  LUKS2 is stronger against guessing, and can be weighed separately.
- No network in the installer.
- No NVIDIA drivers.
- The first upgrade leaves the kernel for later, instead of rebooting.
- The disk passphrase is typed as on a US keyboard.
- Taking gatherd from the stick when the stick is what was booted.
- The questions, and the order of them.

## 10. Left to the builder

File layout within `installer/`, how the questions look on a text console, exact
partition alignment, and how the test types the answers.
