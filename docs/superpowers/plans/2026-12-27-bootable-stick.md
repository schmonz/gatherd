# Bootable Stick Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One USB stick, made and filled on pet-power-plant, boots a BIOS or UEFI laptop into a script that reports what the installer would find, and changes nothing.

**Architecture:** `fleet/make-stick` partitions a stick once and puts GRUB on it. That GRUB only finds the `GATHERD` partition and reads the menu from there, so `fleet/write-stick`, which never formats, can change everything after it. The menu boots Arch's unmodified image from a file, and the image starts `installer/install` by itself.

**Tech Stack:** bash, GRUB 2.14 (`grub-mkstandalone`), `sgdisk`, `mtools`, `mkfs.ext4`, QEMU. No sudo in any test.

**Spec:** `docs/superpowers/specs/2026-12-27-arch-installer-design.md`, section 8 step 1, with sections 4, 5.1 and 7 as far as they concern it.

## Global Constraints

- Partitions: 1 MB BIOS GRUB (`ef02`); 64 MB FAT32 EFI (`ef00`); the rest ext4, labelled `GATHERD`.
- `make-stick` refuses anything that is not a removable USB disk, shows what is on it, and wants the device's name typed back. `write-stick` never formats.
- Today's stick contents and `scripts/gatherd-stick` keep working unchanged. A plain ext4 `GATHERD` stick made earlier can still be filled, and still helps REST.
- Nothing here writes to a disk of the machine that booted the stick.
- 1 GB of RAM is enough.
- Runs on Linux Mint, so nothing in `fleet/` or `tests/vm-install` may assume pacman.

## Not in this plan

Asking questions, partitioning, `pacstrap`, the package databases, the git bundle of gatherd, the extra packages, and "installed disk first" in the menu. They come with the code that uses them, in the plans for steps 2 and 3.

## Measured, 2026-12-27, on pet-power-plant

- The image copies the `script=` file to `/tmp/startup_script` and runs that on tty1 (its `/root/.automated_script.sh`). So the script cannot find its helpers through `$0`; they are under `/run/archiso/img_dev`. When it ends, a root shell follows.
- That script's comments warn that `pacman-init` may still be running when it starts. Step 2 has to wait for it; this plan does not use pacman.
- The image has `jq`, `python3`, `whiptail` and `dmidecode`. It has no `git` and no `dialog`.
- `archlinux-2026.12.01-x86_64.iso` is 1,333,084,160 bytes, sha256 `f8afaefe7db7f33017f6b510526f565867b4482977c68e8b2d3b6471f274f468`, the same as in `sha256sums.txt`. `https://archive.archlinux.org/iso/2026.12.01/` serves it and its `.sig`.
- `official/` is 2.3G and the published fleet packages 2.6G. With the image that makes 6.2G.
- GRUB written into a regular file, by filling in the block list of `core.img` and the start sector in `boot.img`, boots in SeaBIOS. No block device and no root needed.

## Decisions this plan adds

- **One code path for sticks and image files.** `make-stick` writes by offset into the whole device, so the tests exercise what a real stick gets. The BIOS boot code is written as in the spike, because `grub-install` wants a real disk and root.
- **The Arch image is pinned in git** (`fleet/arch-image`: sha256 and URL). Its signature is checked when the pin changes and the check goes in the commit message; `write-stick` then checks the sha256. A new image is therefore a commit, made after `tests/vm-install` passes with it.
- **GRUB looks for the stick's own UUID**, not its label, so a second `GATHERD` stick cannot answer for it.
- **The report reaches the tests through a virtio port** named `gatherd.test`, not a serial console. No laptop has one, so real machines need no test setting.

## Review Focus

1. The wrong device is named, such as an internal disk, a USB hard disk or a partition. Nothing may be written. (Task 1)
2. The stick is mounted by the desktop when `make-stick` runs. It is unmounted first, or refused; never written under a live mount. (Task 1)
3. The image download is cut off or altered. It must not reach a stick that then says `COMPLETE`. (Task 2)
4. A stick is made and never filled, or filling was interrupted. Booting it must say so in a sentence. (Tasks 1, 3)
5. The laptop's clock is years behind, or a disk has no model name or partitions. The report must still be right. (Task 3)

## Files

| File | Responsibility |
|---|---|
| `fleet/make-stick` | Partition a stick, format it, put GRUB on it. Once per stick |
| `fleet/arch-image` | Which Arch image goes on a stick |
| `fleet/write-stick` | Also copies the image, the menu and the installer |
| `installer/grub.cfg` | The boot menu, on the ext4 partition |
| `installer/look.sh` | Functions that find out about the machine and the stick |
| `installer/install` | What the image starts. For now it reports and offers to turn off |
| `tests/fleet-make-stick`, `tests/installer-look` | Unit tests, run by `tests/gates` |
| `tests/vm-install` | Boots the real thing in VMs |

---

### Task 1: Make a stick

**Files:** Create `fleet/make-stick`, `tests/fleet-make-stick`. Modify `fleet/write-stick` (`explain`), `tests/fleet-write-stick`, `tests/gates`.

**Interfaces — produces:**
- `fleet/make-stick <device|image file>`. Exit 0 when made, 1 when refused.
- `FLEET_STICK_FACTS="<type> <tran> <rm>"` overrides what `lsblk` says, and makes the checks apply to a file. `FLEET_STICK_CONTENTS=<dir>` fills the ext4 partition from a directory (`mkfs.ext4 -d`). Both are for tests.
- GRUB on the stick runs `configfile /boot/grub/grub.cfg` from the ext4 partition.

- [ ] **Step 1: Write the failing test.** `tests/fleet-make-stick`, in the style of `tests/fleet-write-stick`, on a sparse 300 MB file. It skips nothing: if `grub-mkstandalone` for either platform, `sgdisk` or `mcopy` is missing, it fails and says which package to install.

```bash
for facts in "disk sata 0" "disk nvme 0" "disk usb 0" "part usb 1" "rom usb 1"; do
    refute "'$facts' is refused" make "$facts" "$(basename "$IMG")"
    assert "  and nothing is written" cmp -s "$IMG" "$WORK/before"
done
refute "typing something else stops it" make "disk usb 1" yes
assert "  and nothing is written" cmp -s "$IMG" "$WORK/before"
assert "typing the name back makes a stick" make "disk usb 1" "$(basename "$IMG")"
assert "partition 1 is GRUB's, 1 MB"  part 1 EF02 2048
assert "partition 2 is EFI, 64 MB"    part 2 EF00 131072
assert "partition 3 is ext4, labelled GATHERD" test "$(blkid -p -O "$OFFSET3" -s LABEL -o value "$IMG")" = GATHERD
assert "owned by who asked"           root_owner_is "$(id -u)"        # debugfs -R 'stat /'
assert "UEFI finds a boot file"       mdir -i "$IMG@@$OFFSET2" ::/EFI/BOOT/BOOTX64.EFI
assert "BIOS finds boot code"         test "$(tail -c +511 "$IMG" | head -c 2 | xxd -p)" = 55aa
assert "making it again works"        make "disk usb 1" "$(basename "$IMG")"
```

`make <facts> <answer>` runs the script with `FLEET_STICK_FACTS` and the answer on stdin. `part <n> <type> <sectors>` reads `sgdisk -i`.

- [ ] **Step 2: Run it.** `tests/fleet-make-stick`. Expected: FAIL, `fleet/make-stick: No such file`.
- [ ] **Step 3: Implement `fleet/make-stick`.** In this order:
  1. Check the tools. Get the facts from `lsblk -dnro TYPE,TRAN,RM`; unless they are `disk usb 1`, refuse and name what the device is. A regular file with no `FLEET_STICK_FACTS` needs no check. Without write permission, say to use sudo.
  2. Build both GRUBs in a temporary directory, so a failure there leaves the stick alone. Modules: the spike's list plus `search_fs_uuid`, `all_video`, `sleep`, `halt`, `reboot`. Fail if `core.img` is over 1 MB. The embedded configuration searches for the UUID chosen for this stick; if there is no `/boot/grub/grub.cfg`, it prints "This stick is empty. Run fleet/write-stick on the fleet builder." and waits.
  3. Show `lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL`, and ask for the name.
  4. Unmount every mounted partition of it. If one will not go, stop.
  5. `sgdisk --zap-all`, then the three partitions; `mkfs.ext4 -L GATHERD -U <uuid> -E offset=…,root_owner=…`, with the owner from `SUDO_UID` and `SUDO_GID` when set; the FAT image; the BIOS boot code. Wipe old signatures at the start of partition 3 first.
  6. `sync`, `blockdev --rereadpt` on a device, and say to run `fleet/write-stick`.
- [ ] **Step 4: Run it.** Expected: all pass, and `shellcheck fleet/make-stick` is silent.
- [ ] **Step 5: Point `write-stick` at it.** `explain` prints `sudo fleet/make-stick /dev/sdX` in place of the `mkfs.ext4` command. Change the assertion in `tests/fleet-write-stick` to `grep -q 'fleet/make-stick /dev/sdX'` and see it fail first. Add `fleet-make-stick` to the list in `tests/gates`.
- [ ] **Step 6: Commit.** `Make a USB stick that can boot`

### Task 2: Fill it with something to boot

**Files:** Create `fleet/arch-image`, `installer/grub.cfg`. Modify `fleet/write-stick`, `tests/fleet-write-stick`.

**Interfaces — produces, on the stick:** `boot/arch.iso`, `boot/grub/grub.cfg`, `installer/`. `FLEET_ARCH_IMAGE=<pin file>` overrides `fleet/arch-image`, whose one line is `<sha256>  <url>`.

- [ ] **Step 1: Check the image's signature.** Download the `.sig`; get the signing key from archlinux.org's web key directory and compare its fingerprint with the one on `https://archlinux.org/download/`. Run `gpg --verify` in a temporary keyring. Expected: `Good signature`. Keep the output for the commit message. If it is anything else, stop.
- [ ] **Step 2: Write the failing tests** in `tests/fleet-write-stick`, with a small file behind a `file://` URL as the image:

```bash
assert "the Arch image is on it"       cmp -s "$WORK/upstream/arch.iso" "$S/boot/arch.iso"
assert "and a boot menu"               cmp -s "$REPO/installer/grub.cfg" "$S/boot/grub/grub.cfg"
assert "and the installer"             test -x "$S/installer/install"
assert "the image is downloaded once"  written_again_without_upstream
refute "an image that does not match its checksum is refused" write_with_wrong_sum
refute "  without calling the stick complete" test -e "$S/COMPLETE"
refute "  or leaving it on the stick"  grep -q altered "$S/boot/arch.iso"
```

The refusal comes before `COMPLETE` is removed when the image has to be downloaded, so a good stick stays good: also assert that a stick already complete is unchanged by a failed download.

- [ ] **Step 3: Run them.** Expected: the new ones FAIL.
- [ ] **Step 4: Implement.** `arch_image` prints the path of a verified copy in `$DIR/images`, downloading to `.part` first; it runs before anything on the stick changes. Copy with `rsync -t`, so that an unchanged image is not copied again, and count its size in `need`. Copy `installer/` from the checkout `write-stick` is in, with `--delete`. Refuse `boot` and `installer` when they are symlinks, as the other directories. On a stick with no EFI partition beside it, say once that it will not boot and that `fleet/make-stick` makes one that does; fill it anyway.
- [ ] **Step 5: Write `installer/grub.cfg`.** 10 seconds, then the first entry:

```
menuentry "Look at this machine (changes nothing)" {
  probe --set uuid --fs-uuid $root
  loopback loop /boot/arch.iso
  linux (loop)/arch/boot/x86_64/vmlinuz-linux archisobasedir=arch img_dev=UUID=$uuid img_loop=/boot/arch.iso script=/run/archiso/img_dev/installer/install
  initrd (loop)/arch/boot/x86_64/initramfs-linux.img
}
menuentry "Turn off" { halt }
```

`installer/install` is a placeholder until Task 3: `#!/bin/bash` and one `echo`.

- [ ] **Step 6: Run them.** Expected: all pass. Add to the header of `write-stick` what it now writes.
- [ ] **Step 7: Commit.** `Put Arch's own image on the stick`, with the signature check in the message.

### Task 3: Look, and report

**Files:** Create `installer/look.sh`, `tests/installer-look`. Modify `installer/install`, `tests/gates`.

**Interfaces — produces**, for step 2's installer to reuse. All read `STICK` (default `/run/archiso/img_dev`), `SYS` (`/sys`) and `PROC` (`/proc`):
- `look_firmware` prints `UEFI` or `BIOS`.
- `look_ram_mb` prints a number.
- `look_disks` prints one line a disk: `<path>\t<size>\t<maker and model, or "unknown">\t<what is on it, or "empty">`. Never the stick, loop devices, optical drives or zram.
- `look_stick` prints one sentence for each thing wrong, and returns 1 if there is any.
- `look_clock` moves the clock forward to `built_at` in `COMPLETE` if it is behind, and says so. Never backward.
- `look_report` prints it all in at most 24 lines of 80 characters, with the network and graphics hardware from `lspci`, and ends in `Ready to install.` or `Not ready:` and the reasons.

- [ ] **Step 1: Write the failing test**, `tests/installer-look`, with `lsblk`, `findmnt`, `lspci` and `date` stubbed in `PATH` and a small stick in a directory. One assertion for each of:
  - UEFI with `$SYS/firmware/efi`, BIOS without
  - a 1 GB machine (`MemTotal: 983040 kB`) is ready; 512 MB is `Not ready: this machine has 512 MB of memory, and needs 1 GB`
  - two disks and the stick give two lines; a disk with no model says `unknown`; one with no partitions says `empty`; no disk at all is `Not ready: no disk to install on`
  - no `COMPLETE` gives `the stick was never finished; run fleet/write-stick again`
  - a package in `SHA256SUMS` that is missing from `official/`, or in the manifest and missing from `fleet/`, is counted: `2 packages are missing from the stick`
  - a clock at 2015 is set to `built_at`; a clock after it is left alone
  - a report with four disks still fits in 24 lines of 80 characters
- [ ] **Step 2: Run it.** Expected: FAIL, no `installer/look.sh`.
- [ ] **Step 3: Implement both files.** `installer/install` sources `$STICK/installer/look.sh`, prints the report on the screen, copies it to `/dev/virtio-ports/gatherd.test` if that exists, followed by a line `END`, and then asks: Enter turns the machine off, `s` leaves a shell. If `look.sh` cannot be read it says the stick is damaged.
- [ ] **Step 4: Run it.** Expected: all pass, `shellcheck` silent. Add `installer-look` to `tests/gates` and run `tests/gates`. Expected: 0 failed.
- [ ] **Step 5: Commit.** `Report what the installer would find`

### Task 4: Boot it in VMs

**Files:** Create `tests/vm-install`. Modify `CLAUDE.md` (Testing), `README.md` (the `write-stick` paragraph).

**Interfaces — produces:** `tests/vm-install [<scenario>...]`, `--list`; every scenario when none is named. It uses `$GATHERD_FLEET_DIR`, as `tests/vm-converge` does, and nothing in it needs sudo. It takes over no builder state except the lock that `write-stick` holds.

- [ ] **Step 1: Write it.** Fill a directory with the real `write-stick` (`FLEET_STICK_FS`), then make an 8 GB sparse image with the real `make-stick` (`FLEET_STICK_CONTENTS`). Attach it as a removable `usb-storage` device on `qemu-xhci`, with no network card, an empty 8 GB SATA disk, and a `virtserialport` named `gatherd.test` going to a file. Wait at most 180 seconds for `END`; on a timeout keep a `screendump` and print its path. Scenarios:
  - `bios`: SeaBIOS, 1 GB of RAM. Report says `BIOS` and `Ready to install.`
  - `uefi`: OVMF, 2 GB. Report says `UEFI` and `Ready to install.`
  - `clock`: `-rtc base=2015-01-01`. Report says the clock was moved.
  - `incomplete`: no `COMPLETE`. Report says the stick was never finished.
  - `unfilled`: a stick straight from `make-stick`. No `END`; the VM is still running after 20 seconds, and the screendump, looked at once by whoever runs this first, shows the sentence from Task 1.

  After each, assert that the SATA disk is still all zeros and that the stick image has not changed.
- [ ] **Step 2: Run it on pet-power-plant** from `converge-src`, at this branch's commit. Expected: every scenario passes. Look at one screendump of the report in BIOS and one in UEFI for wrapped or missing lines.
- [ ] **Step 3: See it fail once.** Rename `installer/look.sh` on the stick. Expected: `bios` fails and names the screendump, which shows that the stick is damaged.
- [ ] **Step 4: Check that REST still uses such a stick.** `tests/vm-converge stick`. Expected: pass.
- [ ] **Step 5: Document.** Two sentences in `CLAUDE.md` on `tests/vm-install`; in `README.md`, `make-stick` once and `write-stick` before each trip. The README keeps the EndeavourOS installer as the way to install.
- [ ] **Step 6: Commit.** `Boot the stick in VMs`

Then the whole-branch review, `tests/gates`, `ansible-lint`, and merge.

### Task 5: Real laptops

Done by the human, about 15 minutes for each laptop once the stick is written. The stick needs 8 GB and is erased.

- [ ] **Step 1:** On pet-power-plant: `lsblk -o NAME,SIZE,MODEL,TRAN`, then `sudo fleet/make-stick /dev/sdX`, unplug it, plug it in, `fleet/write-stick`.
- [ ] **Step 2:** X270: F12 at power-on, choose the stick. Secure Boot must be off. Expected: `UEFI` and `Ready to install.` Take a photo.
- [ ] **Step 3:** T60: the same. Expected: `BIOS` and `Ready to install.` Take a photo.
- [ ] **Step 4:** If the T60 does not start it, mark the protective MBR's partition active and try again, since some BIOSes want that of any disk they boot: `printf '\x80' | sudo dd of=/dev/sdX bs=1 seek=446 conv=notrunc`. If that is what it takes, check that the X270 still boots the stick, and make it part of `make-stick` with a test.
- [ ] **Step 5:** Write what was seen into section 2 of the spec, which says real firmware was not measured.
