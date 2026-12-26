# Shared by install.sh and uninstall.sh. Standard DKMS 3 layout on x86_64.
NAME=d30-hwmon
MODULE=d30_hwmon
VERSION=1.5.1
SRC=/usr/src/$NAME-$VERSION
TREE=/var/lib/dkms/$NAME
BOOT=/etc/modules-load.d/$MODULE.conf
LIVE=/sys/module/$MODULE
inputs=(d30_hwmon.c Makefile dkms.conf)

fail() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
exists() { [[ -e $1 || -L $1 ]]; }
directory() { [[ -d $1 && ! -L $1 && -r $1 && -x $1 ]]; }
regular() { [[ -f $1 && ! -L $1 && -r $1 ]]; }
module_file() { regular "$1" && [[ ${1##*/} =~ ^d30_hwmon\.ko(\.(gz|xz|zst))?$ ]]; }

# Only recognize the three exact release files. Never recursively delete /usr/src.
check_source() {
    local file entries
    directory "$SRC" || return 1
    entries=("$SRC"/*)
    [[ ${#entries[@]} == 3 ]] || return 1
    for file in "${inputs[@]}"; do
        regular "$SRC/$file" && cmp -s "$DIR/$file" "$SRC/$file" || return 1
    done
}

remove_source() {
    check_source && ! exists "$TREE/$VERSION" || return 1
    rm -- "$SRC/d30_hwmon.c" "$SRC/Makefile" "$SRC/dkms.conf" && rmdir -- "$SRC"
}

owned_boot() {
    regular "$BOOT" && cmp -s "$BOOT" <(printf '%s\n' "$MODULE")
}

loaded_version() {
    directory /sys/module || return 1
    if exists "$LIVE"; then
        local version
        directory "$LIVE" && read -r version < "$LIVE/version" && [[ -n $version ]] || return 1
        echo "$version"
    fi
}

# Empty output means absent only after a successful filesystem scan.
disk_file() {
    local base=/lib/modules/$1 paths
    directory "$base" || return 1
    paths=$(find "$base" -name "$MODULE.ko*") || return 1
    if [[ -n $paths ]]; then
        [[ $paths != *$'\n'* ]] && module_file "$paths" || return 1
        echo "$paths"
    fi
}

disk_version() {
    local paths version
    paths=$(disk_file "$1") || return 1
    if [[ -n $paths ]]; then
        version=$(modinfo -F version "$paths") && [[ -n $version ]] || return 1
        echo "$version"
    fi
}

declare -A retained_files=()
# Uninstall checks retained versions. Install also records the original file
# path and digest so a same-version replacement cannot escape detection.
check_other_installs() {
    local k v file actual digest
    while read -r k v; do
        [[ -n $k ]] || continue
        if [[ ${2:-} == verify && ${OFF_KERNEL[$k]:-} != "$v" ]]; then
            warn "Lost installed DKMS state for $NAME/$v on $k."
            return 1
        fi
        file=$(disk_file "$k") && [[ -n $file ]] &&
            actual=$(modinfo -F version "$file") && [[ $actual == "$v" ]] || {
                warn "Cannot confirm retained $NAME/$v on $k. Check DKMS and /lib/modules."
                return 1
            }
        [[ -n ${2:-} ]] || continue
        digest=$(sha256sum -- "$file") || { warn "Cannot hash $NAME/$v on $k."; return 1; }
        if [[ $2 == record ]]; then
            retained_files[$k]=$digest
        elif [[ ${retained_files[$k]} != "$digest" ]]; then
            warn "Changed module file for $NAME/$v on $k."
            return 1
        fi
    done <<< "$1"
}

verify_disk() {
    local actual
    actual=$(disk_version "$KERNEL") && [[ $actual == "$1" ]] || return 1
    if [[ -n $1 ]]; then
        actual=$(modinfo -k "$KERNEL" -F version "$MODULE") && [[ $actual == "$1" ]] || return 1
    fi
}

# Refuse broken registrations, ambiguous status and DKMS mismatch annotations.
declare -A OFF_KERNEL=()
inventory() {
    local line v k state path
    local -A seen=()
    STATUS=$(dkms status -m "$NAME") || return 1
    INSTALLED='' REGISTERED=no BUILT=no TARGET_KERNELS=()
    HISTORY='' OTHER_INSTALLED='' OTHER_VERSIONS=()
    OFF_KERNEL=()
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        if [[ $line =~ ^d30-hwmon/([0-9]+(\.[0-9]+)*):\ added$ ]]; then
            v=${BASH_REMATCH[1]} k='' state=added
        elif [[ $line =~ ^d30-hwmon/([0-9]+(\.[0-9]+)*),\ ([a-zA-Z0-9_+.~-]+),\ x86_64:\ (built|installed)$ ]]; then
            v=${BASH_REMATCH[1]} k=${BASH_REMATCH[3]} state=${BASH_REMATCH[4]}
        else
            warn "Inspect unexpected DKMS status: $line"
            return 1
        fi
        [[ $k != . && $k != .. ]] || return 1
        seen[$v]=yes
        # A historical registration must never alias the candidate source.
        directory "$TREE/$v" && directory "/usr/src/$NAME-$v" &&
            [[ $(readlink -f "$TREE/$v/source") == "/usr/src/$NAME-$v" ]] || {
                warn "Unexpected source for $NAME/$v"
                return 1
            }
        if [[ $state == installed && $k == "$KERNEL" ]]; then
            [[ -z $INSTALLED ]] || return 1
            INSTALLED=$v
        elif [[ $state == installed ]]; then
            [[ -z ${OFF_KERNEL[$k]:-} ]] || return 1
            OFF_KERNEL[$k]=$v
        fi
        if [[ $v == "$VERSION" ]]; then
            REGISTERED=yes
            if [[ $k == "$KERNEL" ]]; then BUILT=yes; fi
            if [[ $state == installed ]]; then TARGET_KERNELS+=("$k"); fi
        else
            OTHER_VERSIONS+=("$v")
            HISTORY+="$line"$'\n'
            if [[ $state == installed ]]; then OTHER_INSTALLED+="$k $v"$'\n'; fi
        fi
    done <<< "$STATUS"
    # DKMS status can omit incomplete directories, even with exit status 0.
    for path in "$TREE"/[0-9]*; do
        v=${path##*/}
        [[ $v =~ ^[0-9]+(\.[0-9]+)*$ && ${seen[$v]:-} == yes ]] || {
            warn "Inspect unreported DKMS directory $path"
            return 1
        }
    done
}

check_build() {
    local dir=$TREE/$1/$KERNEL/x86_64/module files value
    directory "$dir" || return 1
    files=("$dir/$MODULE.ko"*)
    [[ ${#files[@]} == 1 ]] && module_file "${files[0]}" || return 1
    value=$(modinfo -F name "${files[0]}") && [[ $value == "$MODULE" ]] || return 1
    value=$(modinfo -F version "${files[0]}") && [[ $value == "$1" ]] || return 1
    value=$(modinfo -F vermagic "${files[0]}") && [[ ${value%% *} == "$KERNEL" ]]
}

preflight() {
    local tool path file
    [[ $(id -u) == 0 ]] || fail "Run as root"
    umask 022
    shopt -s nullglob dotglob
    for tool in uname flock dkms modinfo modprobe depmod find cmp rm rmdir readlink "$@"; do
        command -v "$tool" >/dev/null || fail "Missing $tool. Install prerequisites first."
    done
    KERNEL=$(uname -r)
    [[ $(uname -s) == Linux && $(uname -m) == x86_64 && $KERNEL =~ ^[a-zA-Z0-9][a-zA-Z0-9_+.~-]*$ ]] ||
        fail "Expected Linux x86_64 with a standard kernel release"
    DKMS_VERSION=$(dkms --version)
    [[ $DKMS_VERSION =~ ^dkms[-\ ](3\.[0-9]+\.[0-9]+)([-+~].*)?$ ]] || fail "Require DKMS 3"
    DKMS_VERSION=${BASH_REMATCH[1]}
    for path in /run /usr/src /var/lib/dkms /etc/modules-load.d /sys/module; do
        directory "$path" || fail "Missing or unsafe directory: $path"
    done
    # /run is administrator-owned. Never truncate an existing lock file.
    path=/run/d30-hwmon.lock
    if exists "$path"; then regular "$path" || fail "Unsafe lock"; fi
    exec 9>>"$path"
    flock -n 9 || fail "Another d30-hwmon operation is active"
    [[ $DIR != /usr/src/"$NAME"-* && $DIR != "$TREE" && $DIR != "$TREE/"* ]] ||
        fail "Run from a separate trusted checkout"
    for file in "${inputs[@]}"; do
        regular "$DIR/$file" || fail "Missing or unsafe input: $file"
    done
    if exists "$SRC"; then check_source || fail "Unexpected source at $SRC. Preserve and inspect it."; fi
    if exists "$TREE"; then directory "$TREE" || fail "Unsafe DKMS directory"; fi
    inventory || fail "Cannot determine DKMS state"
    if [[ $REGISTERED == yes ]]; then
        check_source ||
            fail "Check DKMS registration and source for $NAME/$VERSION"
    elif exists "$TREE/$VERSION"; then
        fail "Unrecognized DKMS tree at $TREE/$VERSION"
    fi
    LOADED=$(loaded_version) || fail "Cannot determine loaded version"
    verify_disk "$INSTALLED" || fail "DKMS and module file disagree for $KERNEL. Check dkms status and modinfo."
    [[ -z $LOADED || $LOADED == "$INSTALLED" ]] || fail "Running $LOADED differs from installed ${INSTALLED:-none}"
    BOOT_STATE=absent
    if exists "$BOOT"; then
        regular "$BOOT" || fail "Unsafe boot configuration: $BOOT"
        if owned_boot; then BOOT_STATE=owned; else BOOT_STATE=custom; fi
    fi
    echo "Kernel $KERNEL, installed ${INSTALLED:-none}, loaded ${LOADED:-none}, boot $BOOT_STATE"
    echo "$STATUS"
}
