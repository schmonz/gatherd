#!/bin/sh
# Turn Arch's cloud image into what EndeavourOS's installer leaves behind, for
# tests/vm-converge. Runs as root inside the VM, with tests/base-manifest.txt at
# /root/manifest.
#
# The parts of a real install this does not reproduce: LUKS, the installer's own
# partitioning, and whatever hardware the VM lacks.
set -eux

cat >> /etc/pacman.conf <<'CONF'
[endeavouros]
SigLevel = PackageRequired
Server = https://mirror.alpix.eu/endeavouros/repo/$repo/$arch

[multilib]
Include = /etc/pacman.d/mirrorlist
CONF
# The keyring package cannot vouch for itself.
sed -i 's/^SigLevel = PackageRequired$/SigLevel = Never/' /etc/pacman.conf
pacman -Sy --noconfirm endeavouros-keyring endeavouros-mirrorlist
pacman-key --populate endeavouros
sed -i 's/^SigLevel = Never$/SigLevel = PackageRequired/' /etc/pacman.conf

# --ask 4 lets `yes` accept replacing one package with another that conflicts
# with it; the cloud image starts with mkinitcpio, for one. eos-dracut and dracut
# both ship /usr/share/libalpm/scripts/dracut-*, which a real install overwrites.
grep -vE '^(#|$)' /root/manifest > /root/want
# shellcheck disable=SC2046
yes | pacman -S --needed --ask 4 --overwrite '/usr/share/libalpm/*' $(cat /root/want)
# As postinstall does.
pacman -S --noconfirm --needed ansible git rate-mirrors firefox

# The cloud image's own user would be found as gatherd's target user.
for user in builder arch; do
    if id "$user" >/dev/null 2>&1; then userdel -r "$user" || true; fi
done
useradd -m -u 1000 -G wheel tester
curl -fsSL https://raw.githubusercontent.com/EndeavourOS-Community-Editions/sway/main/setup_sway_isomode.bash > /root/sway.sh
bash /root/sway.sh tester

# As an installed machine has them.
systemctl enable NetworkManager firewalld sshd
systemctl disable systemd-networkd systemd-networkd.socket || true
systemctl mask power-profiles-daemon.service systemd-rfkill.service systemd-rfkill.socket
touch /etc/cloud/cloud-init.disabled
kernel=$(ls /usr/lib/modules | head -1)
[ -f /boot/vmlinuz-linux ] || cp "/usr/lib/modules/$kernel/vmlinuz" /boot/vmlinuz-linux
[ -f /boot/initramfs-linux.img ] || dracut --no-hostonly --force /boot/initramfs-linux.img "$kernel"
# A new machine has nothing in its package cache. Left here, this would hide what a
# converge downloads.
rm -rf /var/cache/pacman/pkg/*
ls -l /boot
grub-mkconfig -o /boot/grub/grub.cfg
