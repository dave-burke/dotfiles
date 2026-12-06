#!/usr/bin/env bash

set -uo pipefail

DEFAULT_STEP=10
BACKLIGHT_ROOT=${BRIGHTNESS_BACKLIGHT_ROOT:-/sys/class/backlight}
CACHE_DIR=${XDG_RUNTIME_DIR:-/tmp}
DDC_CACHE="$CACHE_DIR/brightness-ddc-level-$UID"
DDC_BUS_CACHE="$CACHE_DIR/brightness-ddc-bus-$UID"
DDC_CACHE_TTL=30
DDC_LOCK="/tmp/ddcutil-brightness.lock"

usage() {
    printf 'Usage: %s [up|down] [step]\n' "${0##*/}" >&2
}

is_uint() {
    [[ ${1:-} =~ ^[0-9]+$ ]]
}

find_backlight() {
    local device best="" max
    local best_max=-1

    for device in "$BACKLIGHT_ROOT"/*; do
        [[ -d $device && -r $device/max_brightness ]] || continue
        [[ -r $device/actual_brightness || -r $device/brightness ]] || continue

        max=$(<"$device/max_brightness")
        is_uint "$max" && ((max > 0)) || continue

        if ((max > best_max)); then
            best=$device
            best_max=$max
        fi
    done

    [[ -n $best ]] || return 1
    printf '%s\n' "$best"
}

detect_backend() {
    if BACKLIGHT_DEVICE=$(find_backlight); then
        BACKEND=sysfs
    elif command -v ddcutil >/dev/null 2>&1; then
        BACKEND=ddc
    else
        return 1
    fi
}

sysfs_actual_file() {
    local device=$1
    local name=${device##*/}

    if [[ $name == amdgpu_bl* || $name == apple-panel-bl ]]; then
        printf '%s\n' "$device/brightness"
    elif [[ -r $device/actual_brightness ]]; then
        printf '%s\n' "$device/actual_brightness"
    else
        printf '%s\n' "$device/brightness"
    fi
}

sysfs_read_raw() {
    local device=$1
    local actual_file actual max

    actual_file=$(sysfs_actual_file "$device")
    [[ -r $actual_file && -r $device/max_brightness ]] || return 1

    actual=$(<"$actual_file")
    max=$(<"$device/max_brightness")
    is_uint "$actual" && is_uint "$max" && ((max > 0)) || return 1

    printf '%s %s\n' "$actual" "$max"
}

sysfs_read_level() {
    local actual max

    read -r actual max < <(sysfs_read_raw "$1") || return 1
    printf '%s\n' "$(((actual * 100 + max / 2) / max))"
}

sysfs_set_raw() {
    local device=$1
    local target=$2
    local name=${device##*/}
    local session

    if command -v brightnessctl >/dev/null 2>&1 &&
        brightnessctl --min-value=0 -d "$name" set "$target" >/dev/null 2>&1; then
        return 0
    fi

    if command -v busctl >/dev/null 2>&1; then
        for session in auto self; do
            if busctl call org.freedesktop.login1 \
                "/org/freedesktop/login1/session/$session" \
                org.freedesktop.login1.Session SetBrightness \
                ssu backlight "$name" "$target" >/dev/null 2>&1; then
                return 0
            fi
        done
    fi

    if [[ -w $device/brightness ]]; then
        printf '%s\n' "$target" >"$device/brightness"
        return 0
    fi

    return 1
}

ddc_bus() {
    local bus

    if [[ -r $DDC_BUS_CACHE ]]; then
        bus=$(<"$DDC_BUS_CACHE")
        if is_uint "$bus"; then
            printf '%s\n' "$bus"
            return 0
        fi
    fi

    command -v ddcutil >/dev/null 2>&1 || return 1
    bus=$(ddcutil detect 2>/dev/null |
        awk -F'i2c-' '/I2C bus:/ {print $2; exit}')
    is_uint "$bus" || return 1

    printf '%s\n' "$bus" >"$DDC_BUS_CACHE" 2>/dev/null || true
    printf '%s\n' "$bus"
}

ddc_read_raw() {
    local bus vcp current maximum

    bus=$(ddc_bus) || return 1
    if ! vcp=$(ddcutil --bus "$bus" --terse getvcp 0x10 2>/dev/null); then
        # The monitor may have moved to a different I2C bus.
        rm -f "$DDC_BUS_CACHE"
        bus=$(ddc_bus) || return 1
        vcp=$(ddcutil --bus "$bus" --terse getvcp 0x10 2>/dev/null) || return 1
    fi

    read -r current maximum < <(awk '{print $4, $5}' <<<"$vcp")
    is_uint "$current" && is_uint "$maximum" && ((maximum > 0)) || return 1

    printf '%s %s\n' "$current" "$maximum"
}

ddc_read_level() {
    local cached=""
    local now mtime age
    local raw current maximum level

    if [[ -r $DDC_CACHE ]]; then
        cached=$(<"$DDC_CACHE")
        if is_uint "$cached"; then
            now=$(date +%s)
            mtime=$(stat -c %Y "$DDC_CACHE" 2>/dev/null || printf '0\n')
            age=$((now - mtime))
            if ((age < DDC_CACHE_TTL)); then
                printf '%s\n' "$cached"
                return 0
            fi
        else
            cached=""
        fi
    fi

    exec 9>"$DDC_LOCK"
    if ! flock -w 3 9; then
        if [[ -n $cached ]]; then
            printf '%s\n' "$cached"
            return 0
        fi
        return 1
    fi

    if ! raw=$(ddc_read_raw); then
        if [[ -n $cached ]]; then
            printf '%s\n' "$cached"
            return 0
        fi
        return 1
    fi

    read -r current maximum <<<"$raw"
    level=$(((current * 100 + maximum / 2) / maximum))
    printf '%s\n' "$level" >"$DDC_CACHE" 2>/dev/null || true
    printf '%s\n' "$level"
}

ddc_adjust() {
    local direction=$1
    local step_percent=$2
    local raw current maximum step target level bus

    exec 9>"$DDC_LOCK"
    flock -w 3 9 || return 1

    raw=$(ddc_read_raw) || return 1
    read -r current maximum <<<"$raw"

    step=$((maximum * step_percent / 100))
    ((step < 1)) && step=1

    if [[ $direction == up ]]; then
        target=$((current + step))
    else
        target=$((current - step))
    fi

    ((target > maximum)) && target=maximum
    ((target < 0)) && target=0

    bus=$(ddc_bus) || return 1
    ddcutil --bus "$bus" --noverify setvcp 0x10 "$target" >/dev/null 2>&1 || return 1

    level=$(((target * 100 + maximum / 2) / maximum))
    printf '%s\n' "$level" >"$DDC_CACHE" 2>/dev/null || true
    printf '%s\n' "$level"
}

adjust_brightness() {
    local direction=$1
    local step_percent=$2
    local raw actual maximum step target level

    case $BACKEND in
        sysfs)
            raw=$(sysfs_read_raw "$BACKLIGHT_DEVICE") || return 1
            read -r actual maximum <<<"$raw"

            step=$((maximum * step_percent / 100))
            ((step < 1)) && step=1

            if [[ $direction == up ]]; then
                target=$((actual + step))
            else
                target=$((actual - step))
            fi

            ((target > maximum)) && target=maximum
            ((target < 0)) && target=0

            sysfs_set_raw "$BACKLIGHT_DEVICE" "$target" || return 1
            level=$(((target * 100 + maximum / 2) / maximum))
            printf '%s\n' "$level"
            ;;
        ddc)
            ddc_adjust "$direction" "$step_percent"
            ;;
        *)
            return 1
            ;;
    esac
}

if (( $# == 0 )); then
    if ! detect_backend; then
        printf 'No supported brightness control found\n' >&2
        exit 1
    fi

    case $BACKEND in
        sysfs)
            sysfs_read_level "$BACKLIGHT_DEVICE" || {
                printf 'Could not read backlight brightness\n' >&2
                exit 1
            }
            ;;
        ddc)
            ddc_read_level || {
                printf 'Could not read DDC/CI brightness\n' >&2
                exit 1
            }
            ;;
    esac

    exit 0
fi

if (( $# > 2 )); then
    usage
    exit 1
fi

direction=$1
step=${2:-$DEFAULT_STEP}
step=${step%\%}

if [[ $direction != up && $direction != down ]]; then
    usage
    exit 1
fi

if ! is_uint "$step" || ((step == 0)); then
    printf 'Step must be a positive integer percentage\n' >&2
    exit 1
fi

if ! detect_backend; then
    printf 'No supported brightness control found\n' >&2
    exit 1
fi

if ! level=$(adjust_brightness "$direction" "$step"); then
    printf 'Could not adjust brightness\n' >&2
    exit 1
fi

printf '%s\n' "$level"

if command -v pkill >/dev/null 2>&1; then
    pkill -RTMIN+8 waybar 2>/dev/null || true
fi
