#!/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
unset CDPATH
DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
[[ -f $DIR/lifecycle.sh && ! -L $DIR/lifecycle.sh ]] || { echo "Unsafe lifecycle helper" >&2; exit 1; }
# shellcheck source=lifecycle.sh
source "$DIR/lifecycle.sh"

preflight
if [[ $REGISTERED == no ]]; then
    if exists "$SRC"; then
        fail "Unregistered source at $SRC. Inspect all kernel files and depmod results before manual cleanup. Boot unchanged."
    fi
    echo "$NAME/$VERSION already absent. Leaving any shared boot configuration untouched."
    exit 0
fi
history_before=$HISTORY
check_other_installs "$OTHER_INSTALLED" || fail "Check historical installations before removal."
kernels=("${TARGET_KERNELS[@]}")
for kernel in "${kernels[@]}"; do
    on_disk=$(disk_version "$kernel") && [[ $on_disk == "$VERSION" ]] ||
        fail "Cannot verify $VERSION for $kernel. Inspect DKMS and /lib/modules first."
done
if [[ $LOADED == "$VERSION" ]]; then
    modprobe -r "$MODULE" || fail "Cannot unload $MODULE. Stop users and retry."
    active=$(loaded_version) && [[ -z $active ]] || fail "Cannot confirm unload"
fi
dkms remove -m "$NAME" -v "$VERSION" --all ||
    fail "Removal incomplete. Source and boot configuration retained. Check dkms status -m $NAME."
inventory && [[ $REGISTERED == no && $HISTORY == "$history_before" ]] && ! exists "$TREE/$VERSION" ||
    fail "Cannot verify DKMS removal. Retaining source and boot configuration."
check_other_installs "$OTHER_INSTALLED" || fail "Historical verification failed. Retaining source and boot configuration."
for kernel in "${kernels[@]}"; do
    depmod -a "$kernel" || fail "DKMS removal completed but depmod failed for $kernel. Retaining source. Run depmod -a $kernel."
    on_disk=$(disk_version "$kernel") && [[ -z $on_disk ]] ||
        fail "Cannot confirm module file removal for $kernel. Retaining source."
done
expected=$LOADED
if [[ $expected == "$VERSION" ]]; then expected=''; fi
active=$(loaded_version) && [[ $active == "$expected" ]] || fail "Cannot verify running state"
if (( ${#OTHER_VERSIONS[@]} )); then warn "Previous registrations remain eligible for future DKMS autoinstall."; fi
if [[ -n $OTHER_INSTALLED || $BOOT_STATE == custom || ${#kernels[@]} == 0 ]]; then
    warn "Preserving shared or administrator-managed boot configuration. Review dkms status and $BOOT."
elif [[ $BOOT_STATE == owned ]]; then
    owned_boot && rm -- "$BOOT" && ! exists "$BOOT" || fail "DKMS removed but boot cleanup failed."
fi
remove_source && ! exists "$SRC" || fail "DKMS removed but source cleanup incomplete. Inspect $SRC."
echo "Verified removal of $NAME/$VERSION only."
