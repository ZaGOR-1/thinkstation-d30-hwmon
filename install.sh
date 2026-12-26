#!/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
unset CDPATH
DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
[[ -f $DIR/lifecycle.sh && ! -L $DIR/lifecycle.sh ]] || { echo "Unsafe lifecycle helper" >&2; exit 1; }
# shellcheck source=lifecycle.sh
source "$DIR/lifecycle.sh"

verify_hwmon() {
    local dev name attr found=''
    for dev in /sys/class/hwmon/hwmon*; do
        [[ -r $dev/name ]] || continue
        read -r name < "$dev/name" || continue
        [[ $name == "$MODULE" ]] || continue
        [[ -z $found ]] || return 1
        found=$dev
    done
    [[ -n $found ]] || return 1
    for attr in temp{1..7}_{input,label,raw_low} fan{1..3}_{input,label} in{0..6}_{input,label}; do
        regular "$found/$attr" || { warn "Missing $found/$attr"; return 1; }
    done
    if [[ ! -r $found/intrusion0_alarm ]]; then warn "Optional intrusion alarm unavailable"; fi
}

verify_running() {
    local actual
    actual=$(loaded_version) && [[ $actual == "$1" ]] || return 1
    if [[ -n $1 ]]; then verify_hwmon; fi
}

# DKMS uninstall preserves the old per-kernel build for an explicit reinstall.
rollback() {
    local active
    if [[ $BOOT_STATE == absent && -n $temp_boot && $temp_boot -ef $BOOT ]]; then
        rm -- "$BOOT" || return 1
    fi
    active=$(loaded_version) || return 1
    if [[ -n $active && $active != "$LOADED" ]]; then
        modprobe -r "$MODULE" && verify_running '' || return 1
    fi
    inventory || return 1
    if [[ $INSTALLED != "$previous" ]]; then
        if [[ $INSTALLED == "$VERSION" ]]; then
            dkms uninstall -m "$NAME" -v "$VERSION" -k "$KERNEL" || return 1
        elif [[ -n $INSTALLED ]]; then
            return 1
        fi
        inventory && [[ -z $INSTALLED ]] && verify_disk '' || return 1
        if [[ -n $previous ]]; then
            dkms install -m "$NAME" -v "$previous" -k "$KERNEL" || return 1
        fi
    fi
    depmod -a "$KERNEL" && inventory && [[ $INSTALLED == "$previous" ]] && verify_disk "$previous" || return 1
    # DKMS can itself load a restored build with modprobe_on_install.
    active=$(loaded_version) || return 1
    if [[ -z $LOADED && -n $active ]]; then
        [[ $active == "$previous" ]] && modprobe -r "$MODULE" || return 1
    elif [[ -n $LOADED && -z $active ]]; then
        modprobe "$MODULE" || return 1
    fi
    verify_running "$LOADED" || return 1
    if [[ $BOOT_STATE == absent ]]; then
        ! exists "$BOOT"
    else
        owned_boot
    fi
}

report_state() {
    echo "Inspect before reboot: dkms status -m $NAME, modinfo -k $KERNEL $MODULE, $LIVE/version and $BOOT" >&2
    echo "Disk: $(disk_version "$KERNEL" || echo unknown), running: $(loaded_version || echo unknown) (empty = absent)" >&2
    if exists "$BOOT"; then echo "$BOOT present" >&2; else echo "$BOOT absent" >&2; fi
    dkms status -m "$NAME" >&2 || warn "DKMS status unavailable"
    if [[ -n $previous ]]; then
        echo "After resolving the failure, restore $NAME/$previous for $KERNEL with DKMS and run depmod -a $KERNEL. Previous loaded version: ${LOADED:-none}." >&2
    fi
}

finish() {
    local rc=$?
    trap - EXIT
    # A second catchable interruption must not abandon an in-progress recovery.
    trap '' INT TERM HUP
    set +e
    if (( rc != 0 )); then
        echo "Installation failed during $step (exit $rc)." >&2
        if [[ $activating == yes ]]; then
            if rollback; then
                echo "Rollback verified for $KERNEL only: installed ${previous:-none}, loaded ${LOADED:-none}, boot $BOOT_STATE." >&2
            else
                warn "Rollback FAILED for $KERNEL. Recovery material retained."
                report_state
                adding=no
            fi
        fi
        if [[ -n $retained ]] && ! { inventory && check_other_installs "$retained" verify; }; then
            warn "Other-kernel verification failed, administrator action required. Preserving recovery material."
            adding=no
        fi
        # Avoid leaving a newly registered failed candidate eligible for autoinstall.
        if [[ $adding == yes ]] && exists "$TREE/$VERSION"; then
            if inventory && [[ $REGISTERED == yes && ${#TARGET_KERNELS[@]} == 0 ]] &&
                check_source &&
                dkms remove -m "$NAME" -v "$VERSION" -k "$KERNEL" &&
                inventory && [[ $REGISTERED == no ]] && ! exists "$TREE/$VERSION"; then
                echo "Removed failed candidate registration. Matching source retained for retry." >&2
            else
                warn "Candidate cleanup incomplete. Stop kernel updates until dkms status -m $NAME is reconciled."
            fi
        elif [[ $REGISTERED == yes ]] || exists "$TREE/$VERSION"; then
            warn "Retained $NAME/$VERSION may be selected by autoinstall. Resolve before kernel updates."
        fi
    fi
    if [[ -n $stage ]] && exists "$stage"; then rm -rf -- "$stage" || warn "Inspect $stage"; fi
    if [[ -n $temp_boot ]]; then rm -f -- "$temp_boot" || warn "Inspect $temp_boot"; fi
    exit "$rc"
}

preflight make mktemp cp mv chmod ln sort sha256sum
[[ $BOOT_STATE != custom ]] || fail "Preserving administrator-managed $BOOT. Review before installing."
previous=$INSTALLED
retained=''
for k in "${!OFF_KERNEL[@]}"; do
    retained+="$k ${OFF_KERNEL[$k]}"$'\n'
done
check_other_installs "$retained" record || fail "Check other kernels before installation."
if (( ${#OTHER_VERSIONS[@]} )); then
    # Older DKMS selects among versions left after skipping installed ones.
    printf '%s\n' 3.0.11 "$DKMS_VERSION" | sort -V -C ||
        fail "Multiple versions require DKMS 3.0.11 or later. Preserve the existing installation."
    for v in "${OTHER_VERSIONS[@]}"; do
        printf '%s\n' "$v" "$VERSION" | sort -V -C ||
            fail "Newer $NAME/$v registered. Resolve DKMS autoinstall selection before installing."
    done
fi
if [[ -n $previous && $previous != "$VERSION" ]]; then
    check_build "$previous" || fail "No verified rollback build for $previous"
fi
if [[ $previous == "$VERSION" && $LOADED == "$VERSION" ]]; then
    check_build "$VERSION" || fail "Verify the registered build for $VERSION"
    verify_hwmon || fail "Active installation incomplete. Inspect sysfs and kernel log before retry."
    if [[ $BOOT_STATE == owned ]]; then echo "Already installed and verified."; exit 0; fi
fi
headers=/lib/modules/$KERNEL/build
[[ -r $headers/Makefile && -r $headers/include/config/auto.conf ]] &&
    [[ $(<"$headers/include/generated/utsrelease.h") == "#define UTS_RELEASE \"$KERNEL\"" ]] ||
    fail "Install matching headers for $KERNEL (on PVE: proxmox-headers-$KERNEL) and build tools"

step="source staging"
stage='' temp_boot='' activating=no adding=no
trap finish EXIT
trap 'exit 130' INT TERM HUP
if ! exists "$SRC"; then
    stage=$(mktemp -d /usr/src/.d30-hwmon.XXXXXXXX)
    for file in "${inputs[@]}"; do
        cp -- "$DIR/$file" "$stage/"
        cmp -s "$DIR/$file" "$stage/$file"
    done
    chmod 755 "$stage"
    mv -T -- "$stage" "$SRC"
    stage=''
fi
check_source || fail "Staged source mismatch"
if [[ $REGISTERED == no ]]; then
    step="DKMS add"
    adding=yes
    dkms add -m "$NAME" -v "$VERSION"
fi
if [[ $BUILT == no ]]; then
    step="DKMS build"
    dkms build -m "$NAME" -v "$VERSION" -k "$KERNEL"
fi
step="candidate verification"
check_build "$VERSION" || fail "Candidate name, version or vermagic mismatch"
inventory && [[ $BUILT == yes && $INSTALLED == "$previous" ]] || fail "DKMS state changed"
check_other_installs "$retained" verify || fail "Other-kernel installation changed during preparation."
active=$(loaded_version)
[[ $active == "$LOADED" ]] && verify_disk "$previous" || fail "Module state changed during preparation"
if [[ $BOOT_STATE == absent ]]; then
    temp_boot=$(mktemp /etc/modules-load.d/.d30-hwmon.XXXXXXXX)
    printf '%s\n' "$MODULE" > "$temp_boot"
    chmod 644 "$temp_boot"
fi

activating=yes
if [[ $previous != "$VERSION" && -n $LOADED ]]; then
    step="module unload"
    modprobe -r "$MODULE"
    verify_running '' || fail "Module still loaded"
fi
if [[ $previous != "$VERSION" ]]; then
    if [[ -n $previous ]]; then
        step="previous DKMS uninstall"
        dkms uninstall -m "$NAME" -v "$previous" -k "$KERNEL"
        inventory && [[ -z $INSTALLED ]] && verify_disk '' && check_build "$previous" ||
            fail "Cannot confirm old module removal and retained rollback build"
        check_other_installs "$retained" verify || fail "Other-kernel installation changed during uninstall."
    fi
    step="DKMS install"
    dkms install -m "$NAME" -v "$VERSION" -k "$KERNEL"
    step=depmod
    depmod -a "$KERNEL"
fi
step="installed version verification"
inventory && [[ $INSTALLED == "$VERSION" ]] && verify_disk "$VERSION" || fail "Installed version mismatch"
step="module load"
modprobe "$MODULE"
step="running version and hwmon verification"
verify_running "$VERSION" || fail "Running module or hwmon mismatch"
if [[ -n $retained ]]; then
    step="other-kernel verification"
    inventory && [[ $INSTALLED == "$VERSION" ]] && check_other_installs "$retained" verify ||
        fail "Cannot verify other kernels after activation."
fi
step="boot configuration"
if [[ $BOOT_STATE == absent ]]; then
    # Atomic no-clobber publication. Keep the inode for rollback verification.
    ln -T -- "$temp_boot" "$BOOT"
fi
owned_boot || fail "Boot configuration verification failed"
activating=no
trap - EXIT INT TERM HUP
if [[ -n $temp_boot ]]; then rm -- "$temp_boot" || warn "Inspect $temp_boot"; fi
echo "Installed and verified $NAME/$VERSION on $KERNEL."
if (( ${#OTHER_VERSIONS[@]} )); then echo "Older versions retained. Latest registered version is $VERSION."; fi
if command -v sensors >/dev/null; then
    sensors d30_hwmon-virtual-0 || warn "Optional lm-sensors display failed"
fi
