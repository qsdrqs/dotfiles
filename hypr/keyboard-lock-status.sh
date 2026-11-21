#!/bin/sh

lock_state() {
    state=
    for led in /sys/class/leds/input*::"$1"/brightness; do
        [ -r "$led" ] || continue
        IFS= read -r value < "$led" || continue
        if [ -n "$state" ] && [ "$state" != "$value" ]; then
            printf 'UNKNOWN'
            return
        fi
        state=$value
    done

    case "$state" in
        0) printf 'OFF' ;;
        1) printf 'ON' ;;
        *) printf 'UNKNOWN' ;;
    esac
}

caps=
num=
[ "$(lock_state capslock)" != ON ] || caps="<span color='#FFB454'>Caps Lock on</span>"
[ "$(lock_state numlock)" != OFF ] || num="<span color='#72B6FF'>Num Lock off</span>"

if [ -n "$caps" ] && [ -n "$num" ]; then
    printf '%s  |  %s\n' "$caps" "$num"
else
    # A nonbreaking space lets Hyprlock replace the previous label with a blank texture.
    printf '%s\n' "${caps:-${num:-&#160;}}"
fi
