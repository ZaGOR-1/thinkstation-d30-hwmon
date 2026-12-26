# Loaded only by the isolated test copies. The fixture models one active
# version per kernel, retained DKMS builds and a separate running module.
# "active" models the DKMS kernel-* link independently of the installed file.
: "${scenario:?}" "${sandbox:?}"
[[ $sandbox == "$PWD" && -f trace && -d usr/src ]] || exit 98
id() { if [[ $scenario == nonroot ]]; then echo 1000; else echo 0; fi; }
uname() { case $1 in -r) echo test-pve;; -m) echo x86_64;; -s) echo Linux;; esac; }
flock() { [[ $scenario != locked ]]; }
make() { echo test-pve; }
readlink() {
    local base=${2%/source}
    if [[ $scenario == bad_link ]]; then echo "$SRC"; return; fi
    echo "$sandbox/usr/src/d30-hwmon-${base##*/}"
}
sensors() { [[ $scenario != sensors ]]; }
cp() {
    [[ $scenario != staging ]] || return 1
    /usr/bin/cp "$@"
}
ln() {
    [[ $scenario != boot ]] || return 1
    /usr/bin/ln "$@" || return 1
    if [[ $scenario == term_boot ]]; then kill -TERM "$BASHPID"; fi
}
depmod() {
    echo "depmod $*" >> trace
    if [[ $scenario == depmod && ! -f failed ]]; then : > failed; return 1; fi
}
modinfo() {
    local field=$2 file=$3
    if [[ $scenario == file_version && $1 == -k && $(<"$sandbox/lib/modules/test-pve/d30_hwmon.ko") == 1.5.1 ]]; then
        echo 1.5
        return
    fi
    if [[ $1 == -k ]]; then field=$4; file=$sandbox/lib/modules/$2/d30_hwmon.ko; fi
    [[ -f $file ]] || return 1
    case $field in
        version) cat "$file" ;;
        name) echo d30_hwmon ;;
        vermagic) if [[ $scenario == metadata && $file == *1.5.1/* ]]; then echo bad; else echo "test-pve SMP"; fi ;;
        *) return 1 ;;
    esac
}
modprobe() {
    echo "modprobe $*" >> trace
    local hw=$sandbox/sys/class/hwmon/hwmon73 v
    if [[ $1 == -r ]]; then
        [[ $scenario != busy ]] || return 1
        if [[ $scenario == false_unload ]]; then return 0; fi
        rm -rf -- "$LIVE" "$hw"
        if [[ $scenario == term_unload && ! -f signalled ]]; then
            : > signalled
            kill -TERM "$BASHPID"
        fi
        return 0
    fi
    v=$(<"$sandbox/lib/modules/test-pve/d30_hwmon.ko")
    if [[ $v == 1.5.1 ]]; then
        case $scenario in
            load|load_unloaded|rollback_fail|auto_restore) return 1 ;;
            # Extra trailing newline changes bytes but not the modinfo result.
            r01_content) echo >> "$sandbox/lib/modules/other/d30_hwmon.ko" ;;
            wrong) v=9 ;;
        esac
    fi
    mkdir -p "$LIVE" "$hw"
    echo "$v" > "$LIVE/version"
    echo d30_hwmon > "$hw/name"
    if [[ $scenario == missing_device && $v == 1.5.1 ]]; then echo other > "$hw/name"; fi
    touch "$hw"/temp{1..7}_{input,label,raw_low} "$hw"/fan{1..3}_{input,label} "$hw"/in{0..6}_{input,label}
    if [[ $scenario != optional ]]; then touch "$hw/intrusion0_alarm"; fi
    if [[ $scenario == missing && $v == 1.5.1 ]]; then rm "$hw/in6_label"; fi
}
dkms() {
    local op=$1 v=${5:-} k=${7:-} base file dir state any
    echo "dkms $*" >> trace
    if [[ $op == --version ]]; then
        case $scenario in
            early_dkms) echo dkms-3.0.10 ;;
            boundary) echo dkms-3.0.11 ;;
            *) echo dkms-3.2.2 ;;
        esac
        return
    fi
    [[ $2 == -m && $3 == d30-hwmon ]] || return 90
    if [[ $op == status ]]; then
        [[ $scenario != status ]] || return 1
        if [[ $scenario == malformed ]]; then echo 'd30-hwmon/1.5: broken'; return; fi
        if [[ $scenario == silent_status ]]; then return 0; fi
        for base in "$TREE"/*; do
            v=${base##*/}
            any=no
            for file in "$base"/*/x86_64/module/*.ko; do
                k=${file#"$base"/}; k=${k%%/*}
                state=built
                if [[ -f $base/$k/active ]]; then state=installed; fi
                echo "d30-hwmon/$v, $k, x86_64: $state"
                any=yes
            done
            if [[ $any == no ]]; then echo "d30-hwmon/$v: added"; fi
        done
        return 0
    fi
    [[ $4 == -v && ( $v == 1.5 || $v == 1.5.1 ) ]] || return 91
    base=$TREE/$v
    file=$sandbox/lib/modules/$k/d30_hwmon.ko
    [[ $op == add || $k == test-pve || ( $op == remove && $6 == --all ) ]] || return 92
    case $op in
        add)
            [[ $scenario != add && ! -d $base ]] || return 1
            mkdir -p "$base"
            if [[ $scenario == partial_add ]]; then return 17; fi
            if [[ $scenario == term_add ]]; then kill -TERM "$BASHPID"; fi ;;
        build)
            [[ $scenario != build && $scenario != cleanup && $scenario != retry_build && -d $base ]] || return 1
            mkdir -p "$base/$k/x86_64/module"
            echo "$v" > "$base/$k/x86_64/module/d30_hwmon.ko"
            if [[ $scenario == invalid_artifact ]]; then
                mv "$base/$k/x86_64/module/d30_hwmon.ko" "$base/$k/x86_64/module/d30_hwmon.ko.bak"
            fi ;;
        install)
            [[ $scenario != rollback_fail || $v != 1.5 ]] || return 1
            [[ ! -f $file && -f $base/$k/x86_64/module/d30_hwmon.ko ]] || return 1
            if [[ $scenario == term_rollback && $v == 1.5 ]]; then kill -TERM "$BASHPID"; fi
            echo "$v" > "$file"
            if [[ $scenario == disk_only && $v == 1.5.1 ]]; then return 19; fi
            : > "$base/$k/active"
            if [[ $scenario == r01_marker && $v == 1.5.1 ]]; then rm "$TREE/1.5/other/active"; fi
            if [[ $scenario == auto_restore && $v == 1.5 ]]; then modprobe d30_hwmon; fi
            if [[ $scenario == term_install && $v == 1.5.1 ]]; then kill -TERM "$BASHPID"; fi
            if [[ $scenario == term_rollback && $v == 1.5.1 ]]; then return 23; fi
            if [[ $scenario == install && $v == 1.5.1 ]]; then return 1; fi ;;
        uninstall)
            [[ $(<"$file") == "$v" ]] || return 1
            if [[ $scenario == false_uninstall && $v == 1.5 ]]; then return 0; fi
            rm "$file" "$base/$k/active"
            if [[ $scenario == r01 && $v == 1.5 ]]; then
                rm "$sandbox/lib/modules/other/d30_hwmon.ko" "$base/other/active"
            fi
            if [[ $scenario == partial_uninstall && $v == 1.5 ]]; then return 18; fi ;;
        remove)
            [[ $v == 1.5.1 && $scenario != cleanup && $scenario != remove ]] || return 1
            if [[ $scenario == false_remove ]]; then return 0; fi
            for dir in "$base"/*/; do
                dir=${dir%/}
                [[ $6 == --all || ${dir##*/} == "$k" ]] || continue
                file=$sandbox/lib/modules/${dir##*/}/d30_hwmon.ko
                if [[ -f $dir/active && $scenario != orphan ]]; then rm "$file"; fi
                rm -rf -- "$dir"
                if [[ $scenario == partial_remove ]]; then return 16; fi
            done
            if [[ $scenario == lost_history ]]; then rm "$sandbox/lib/modules/other/d30_hwmon.ko"; fi
            rmdir "$base" ;;
        *) return 93 ;;
    esac
}
