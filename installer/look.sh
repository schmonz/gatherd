#!/bin/bash
STICK=${STICK:-/run/archiso/img_dev}
SYS=${SYS:-/sys}
PROC=${PROC:-/proc}

look_firmware() {
    if [[ -d $SYS/firmware/efi ]]; then echo UEFI; else echo BIOS; fi
}

look_ram_mb() { awk '/^MemTotal:/ {print int($2/1024)}' "$PROC/meminfo"; }

look_disks() {
    local source
    source=$(findmnt -nro SOURCE --mountpoint "$STICK") || return 1
    lsblk --json --tree -o PATH,TYPE,SIZE,VENDOR,MODEL,FSTYPE,LABEL |
        python3 -c '
import json, sys
def devices(d):
    yield d
    for child in d.get("children", []):
        yield from devices(child)
for disk in json.load(sys.stdin)["blockdevices"]:
    path = disk["path"]
    if disk["type"] != "disk" or path.startswith(("/dev/zram", "/dev/ram")):
        continue
    parts = list(devices(disk))
    if any(d["path"] == sys.argv[1] for d in parts):
        continue
    model = " ".join((disk.get(k) or "").strip() for k in ("vendor","model")).strip()
    contents = [d.get("label") or d.get("fstype") or d["path"] for d in parts
                if d is not disk or d.get("fstype")]
    print(path, disk["size"], model or "unknown", ", ".join(contents) or "empty", sep="\t")
' "$source"
}

look_stick() {
    local name missing=0 official=0 fleet=0
    if [[ ! -s $STICK/COMPLETE ]]; then
        echo 'the stick was never finished; run fleet/write-stick again'
        return 1
    fi
    while read -r _ name; do
        ((++official))
        [[ -f $STICK/official/$name ]] || ((++missing))
    done < "$STICK/SHA256SUMS"
    while read -r name; do
        ((++fleet))
        [[ -f $STICK/fleet/$name && -f $STICK/fleet/$name.sig ]] || ((++missing))
    done < <(sed -n 's/^ *"filename": "\(.*\)",\{0,1\}$/\1/p' "$STICK/fleet/manifest.asc")
    if (( !official || !fleet )); then
        echo 'the stick lacks a package list; run fleet/write-stick again'
        return 1
    fi
    if (( missing )); then
        if (( missing == 1 )); then echo '1 package is missing from the stick'
        else echo "$missing packages are missing from the stick"; fi
        return 1
    fi
}

look_clock() {
    local built stamp
    [[ -s $STICK/COMPLETE ]] || return 0
    built=$(sed -n 's/^built_at //p' "$STICK/COMPLETE")
    [[ -n $built ]] && stamp=$(date -d "$built" +%s 2>/dev/null) || return 1
    if (( stamp > $(date +%s) )); then
        date -s "@$stamp" >/dev/null || return 1
        echo "Clock moved forward to $built."
    fi
}

look_report() {
    local ram disks problem path size model contents
    local -a reasons=()
    ram=$(look_ram_mb)
    echo "Gatherd    $(look_firmware)    $ram MB RAM"
    look_clock || reasons+=("cannot check the clock against the stick")
    # MemTotal excludes memory reserved by firmware and the kernel.
    (( ram >= 900 )) || reasons+=("this machine has $ram MB of memory, and needs 1 GB")
    disks=$(look_disks) || disks=''
    if [[ -z $disks ]]; then
        reasons+=("no disk to install on")
    else
        while IFS=$'\t' read -r path size model contents; do
            printf '%.17s  %.8s  %.24s  %.23s\n' "$path" "$size" "$model" "$contents"
        done <<< "$disks" | head -n 8
    fi
    lspci | awk '/VGA|Display controller|3D controller|Ethernet|Network controller/ && ++n<=7 {print substr($0,1,79)}'
    problem=$(look_stick) || reasons+=("$problem")
    if (( ${#reasons[@]} )); then
        printf 'Not ready: %s\n' "${reasons[@]}"
    else
        echo 'Ready to install.'
    fi
}
