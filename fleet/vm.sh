# shellcheck shell=bash
# A throwaway Arch VM, for scripts that source this file.
#
#   image=$(vm_fetch_image <dir>)    newest Arch cloud image, checksum verified
#   vm_start <image> <run-dir>       boot a fresh overlay; 0 once SSH answers
#   vm_update                        full upgrade, plus what building needs
#   vm_ssh <root|builder> <command>  run a command; never reads stdin
#   vm_push <src> <user>:<dest>      rsync -a in
#   vm_pull <user>:<src> <dest>      rsync -a out
#   vm_stop                          power off, then kill if it will not go
#
# Sourcing this takes over the EXIT, INT, TERM and HUP traps, so that no caller
# can end with a VM still running.
#
# Runs on Linux Mint, so nothing here may assume pacman.

: "${VM_CPUS:=8}" "${VM_MEM:=16384}" "${VM_DISK:=60G}"
: "${VM_MEM_LEAST:=$((VM_MEM < 6144 ? VM_MEM : 6144))}" "${VM_MEM_SPARE:=4096}" "${VM_MEMINFO:=/proc/meminfo}"
: "${VM_BOOT_TIMEOUT:=180}" "${VM_BOOT_ATTEMPTS:=3}"
: "${VM_QEMU:=qemu-system-x86_64}"
: "${VM_IMAGE_URL:=https://fastly.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2}"

VM_PID=
VM_PORT=
VM_EXTRA=()          # more QEMU arguments, for callers that want a disk
VM_RUN=
_vm_status=

_vm_say() { printf 'vm: %s\n' "$*" >&2; }

_vm_kill() {
    [ -n "$VM_PID" ] || return 0
    kill "$VM_PID" 2>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        kill -0 "$VM_PID" 2>/dev/null || break
        sleep 0.2
    done
    kill -9 "$VM_PID" 2>/dev/null
    wait "$VM_PID" 2>/dev/null
    VM_PID=
}

trap '_vm_status=$?; _vm_kill; exit "$_vm_status"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

vm_fetch_image() {
    local dir=$1 name=${VM_IMAGE_URL##*/} want have
    if want=$(curl -fsSL --max-time 60 "$VM_IMAGE_URL.SHA256") &&
        want=${want%% *} && [ "${#want}" -eq 64 ]; then
        if [ -f "$dir/$name" ]; then
            have=$(sha256sum < "$dir/$name")
            [ "${have%% *}" = "$want" ] && { echo "$dir/$name"; return 0; }
        fi
        if curl -fsSL --max-time 3600 -o "$dir/$name.part" "$VM_IMAGE_URL"; then
            have=$(sha256sum < "$dir/$name.part")
            if [ "${have%% *}" = "$want" ]; then
                mv "$dir/$name.part" "$dir/$name"
                echo "$dir/$name"
                return 0
            fi
            _vm_say "the downloaded image does not match its checksum"
        fi
    fi
    rm -f "$dir/$name.part"
    if [ -f "$dir/$name" ]; then
        _vm_say "cannot get a newer image; keeping the image from $(date -r "$dir/$name" +%F)"
        echo "$dir/$name"
        return 0
    fi
    _vm_say "cannot get an image, and there is no earlier one"
    return 1
}

vm_update() {
    # rsync among them: the image has none, and vm_push and vm_pull need it.
    vm_ssh root pacman -Syu --noconfirm --needed base-devel git python-yaml rsync >/dev/null
}

_vm_ssh_options() {
    # The guest makes its host key as it boots, so there is nothing to check it
    # against. The connection never leaves loopback. The keepalives end a command
    # in a VM that has hung, but only after ten minutes, because a busy one can
    # be slow to answer.
    printf '%s\n' -i "$VM_RUN/key" -o BatchMode=yes -o IdentitiesOnly=yes \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR -o ConnectTimeout=5 \
        -o ServerAliveInterval=30 -o ServerAliveCountMax=20
}

vm_ssh() {
    local user=$1 options
    shift
    mapfile -t options < <(_vm_ssh_options)
    # In the background and waited for, because bash runs no trap until a
    # foreground child ends, and a build can hold one for hours. -n because a
    # background ssh, and a script read from stdin, must not share it.
    ssh -n -T -p "$VM_PORT" "${options[@]}" "$user@127.0.0.1" "$*" &
    wait $!
}

_vm_rsync() {
    local options
    mapfile -t options < <(_vm_ssh_options)
    rsync -a -e "ssh -p $VM_PORT ${options[*]}" "$@" &
    wait $!
}

vm_push() { _vm_rsync "$1" "${2%%:*}@127.0.0.1:${2#*:}"; }
vm_pull() { _vm_rsync "${1%%:*}@127.0.0.1:${1#*:}" "$2"; }

_vm_seed() {
    local key
    key=$(cat "$VM_RUN/key.pub")
    mkdir -p "$VM_RUN/seed"
    printf 'instance-id: %s\nlocal-hostname: fleet\n' "${VM_RUN##*/}" > "$VM_RUN/seed/meta-data"
    cat > "$VM_RUN/seed/user-data" <<SEED
#cloud-config
disable_root: false
users:
  - name: root
    ssh_authorized_keys: ["$key"]
  - name: builder
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys: ["$key"]
SEED
    # cloud-init's NoCloud source looks for a filesystem labelled cidata.
    genisoimage -quiet -output "$VM_RUN/seed.iso" -volid cidata -joliet -rock \
        "$VM_RUN/seed/user-data" "$VM_RUN/seed/meta-data"
}

_vm_answers() {
    local deadline=$((SECONDS + VM_BOOT_TIMEOUT))
    while [ "$SECONDS" -lt "$deadline" ]; do
        kill -0 "$VM_PID" 2>/dev/null || return 1
        vm_ssh root true 2>/dev/null && return 0
        sleep 1
    done
    return 1
}

# How much memory to give the VM: what was asked for, or less if this machine is
# busy. Measured on 2026-12-26: two test VMs and this machine's own work left too
# little for a 16G build, and with no swap the kernel killed the build. It could as
# well have been somebody's work.
_vm_memory() {
    local available
    available=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' "$VM_MEMINFO")
    available=$((available - VM_MEM_SPARE))
    if [ "$available" -ge "$VM_MEM" ]; then echo "$VM_MEM"; return; fi
    if [ "$available" -lt "$VM_MEM_LEAST" ]; then
        _vm_say "only $((available + VM_MEM_SPARE))M of memory is free here; not starting a VM"
        return 1
    fi
    _vm_say "this machine is busy; giving the VM ${available}M of memory instead of ${VM_MEM}M"
    echo "$available"
}

vm_start() {
    local image attempt memory
    memory=$(_vm_memory) || return 1
    image=$(realpath "$1")
    VM_RUN=$(realpath "$2")
    [ -f "$VM_RUN/key" ] || ssh-keygen -q -t ed25519 -N '' -f "$VM_RUN/key" || return 1
    _vm_seed || return 1
    # cloud-init decides early in boot whether it has anything to do. With its
    # settings on a CD, a busy host could be too slow to show it the CD, and it
    # concluded that it had not: no key, no SSH, two boots in ten (its console said
    # nothing of cloud-init at all, 2026-12-26). So they are on the same kind of disk
    # as the root filesystem, and the serial number says to expect them. The further
    # attempts are for whatever has not been thought of.
    for attempt in $(seq "$VM_BOOT_ATTEMPTS"); do
        rm -f "$VM_RUN/disk.qcow2"
        qemu-img create -q -f qcow2 -b "$image" -F qcow2 "$VM_RUN/disk.qcow2" "$VM_DISK" || return 1
        VM_PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
        : > "$VM_RUN/console.$attempt.log"
        "$VM_QEMU" -enable-kvm -cpu host -m "$memory" -smp "$VM_CPUS" \
            -drive "file=$VM_RUN/disk.qcow2,if=none,id=root" \
            -device virtio-blk-pci,drive=root,bootindex=0 \
            -drive "file=$VM_RUN/seed.iso,if=virtio,format=raw,readonly=on" \
            -smbios type=1,serial=ds=nocloud \
            -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$VM_PORT-:22" \
            "${VM_EXTRA[@]}" -display none -serial "file:$VM_RUN/console.$attempt.log" \
            </dev/null >"$VM_RUN/qemu.$attempt.log" 2>&1 &
        VM_PID=$!
        if _vm_answers; then
            return 0
        fi
        _vm_say "boot $attempt of $VM_BOOT_ATTEMPTS did not answer; see $VM_RUN/console.$attempt.log"
        _vm_kill
    done
    return 1
}

vm_stop() {
    [ -n "$VM_PID" ] || return 0
    vm_ssh root poweroff >/dev/null 2>&1
    for _ in $(seq 30); do
        kill -0 "$VM_PID" 2>/dev/null || break
        sleep 1
    done
    _vm_kill
}
