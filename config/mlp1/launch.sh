#!/usr/bin/env bash
set -euo pipefail
# LOG-SAFE-1. The session log lives on a FAT card and can go unwritable (a bad
# cluster chain, a full card, or the FAT32 4 GiB per-file ceiling). stdout and
# stderr here are inherited from the launcher and point at that file. Under
# set -e a failed echo would abort this script and the game would never start,
# so probe both once and fall back to /dev/null, then never let a log write
# decide whether a game launches.
leaf_log_probe() {
    # A real byte, not a zero-length write: a 0-byte write can succeed without
    # touching the device and would not detect EIO/EFBIG. The subshell ignores
    # SIGXFSZ: past a file-size rlimit the kernel raises it, and its default
    # action would kill this shell before the write could fail with EFBIG.
    ( trap '' XFSZ; printf '\n' ) 2>/dev/null
}
leaf_log_probe >/dev/null 2>&1 || true
if ! leaf_log_probe; then
    exec >/dev/null
fi
if ! leaf_log_probe >&2; then
    exec 2>/dev/null
fi

log() { ( trap '' XFSZ; printf '%s\n' "$*" ) 2>/dev/null || true; }

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# standalone-ra-account-v1. Jawaka exports this child-only account snapshot to
# an authorized emulator launch and to nothing else. Copy it into shell
# variables and unset it before anything runs: every helper below (mkdir, cp,
# awk, grep) inherits this process's environment, and the password
# has no business in any of them. It is re-exported immediately before the
# emulator exec, and never logged, never echoed, never put in argv.
umrk_ra_set_version="${UMRK_RA_ACCOUNT_VERSION+1}"
umrk_ra_set_state="${UMRK_RA_ACCOUNT_STATE+1}"
umrk_ra_set_username="${UMRK_RA_ACCOUNT_USERNAME+1}"
umrk_ra_set_password="${UMRK_RA_ACCOUNT_PASSWORD+1}"
umrk_ra_set_revision="${UMRK_RA_ACCOUNT_REVISION+1}"
umrk_ra_version="${UMRK_RA_ACCOUNT_VERSION-}"
umrk_ra_state="${UMRK_RA_ACCOUNT_STATE-}"
umrk_ra_username="${UMRK_RA_ACCOUNT_USERNAME-}"
umrk_ra_password="${UMRK_RA_ACCOUNT_PASSWORD-}"
umrk_ra_revision="${UMRK_RA_ACCOUNT_REVISION-}"
unset UMRK_RA_ACCOUNT_VERSION UMRK_RA_ACCOUNT_STATE UMRK_RA_ACCOUNT_USERNAME \
    UMRK_RA_ACCOUNT_PASSWORD UMRK_RA_ACCOUNT_REVISION

# RetroArch's per-launch credential handoff (JAWAKA_CHEEVOS_*) is for
# RetroArch only; in a standalone launch it is a leak from the launcher. Its
# values are dropped here, with the snapshot, before any helper runs, and are
# never passed on. The contract still wants the leak reported
# (stale-retroarch-credentials), so the two names the emulator checks are
# handed to it present but empty: presence without the password.
umrk_stale_ra_username="${JAWAKA_CHEEVOS_USERNAME+1}"
umrk_stale_ra_password="${JAWAKA_CHEEVOS_PASSWORD+1}"
scrub_retroarch_credentials() {
    local name
    for name in $(compgen -e); do
        case "$name" in
            JAWAKA_CHEEVOS_*) unset "$name" ;;
        esac
    done
}
scrub_retroarch_credentials

# UMRK_FLYCAST_RA_ROUTE: the launcher's child-only RAOfflineProxy service
# intent, handled like the account snapshot: kept aside, hidden from every
# helper, restored only for the emulator exec. Flycast validates the value
# itself, so an unknown value still reaches it as invalid rather than
# silently turning into "no handoff".
umrk_route_set="${UMRK_FLYCAST_RA_ROUTE+1}"
umrk_route="${UMRK_FLYCAST_RA_ROUTE-}"
unset UMRK_FLYCAST_RA_ROUTE

restore_ra_account_snapshot() {
    if [ -n "$umrk_ra_set_version" ]; then
        export UMRK_RA_ACCOUNT_VERSION="$umrk_ra_version"
    fi
    if [ -n "$umrk_ra_set_state" ]; then
        export UMRK_RA_ACCOUNT_STATE="$umrk_ra_state"
    fi
    if [ -n "$umrk_ra_set_username" ]; then
        export UMRK_RA_ACCOUNT_USERNAME="$umrk_ra_username"
    fi
    if [ -n "$umrk_ra_set_password" ]; then
        export UMRK_RA_ACCOUNT_PASSWORD="$umrk_ra_password"
    fi
    if [ -n "$umrk_ra_set_revision" ]; then
        export UMRK_RA_ACCOUNT_REVISION="$umrk_ra_revision"
    fi
    if [ -n "$umrk_stale_ra_username" ]; then
        export JAWAKA_CHEEVOS_USERNAME=""
    fi
    if [ -n "$umrk_stale_ra_password" ]; then
        export JAWAKA_CHEEVOS_PASSWORD=""
    fi
    if [ -n "$umrk_route_set" ]; then
        export UMRK_FLYCAST_RA_ROUTE="$umrk_route"
    fi
}

if [ -n "${UMRK_ENV_FILE:-}" ] && [ -f "$UMRK_ENV_FILE" ]; then
    # shellcheck source=/dev/null
    . "$UMRK_ENV_FILE"
elif [ -n "${SDCARD_PATH:-}" ] && [ -n "${PLATFORM:-}" ] &&
     [ -f "$SDCARD_PATH/.system/leaf/platforms/$PLATFORM/launcher/env.sh" ]; then
    # shellcheck source=/dev/null
    . "$SDCARD_PATH/.system/leaf/platforms/$PLATFORM/launcher/env.sh"
fi
# The account snapshot is per-launch state from the daemon, never durable
# environment. A value that appears here came from env.sh, which is exactly
# where credentials must not be, so drop it instead of passing it on. The same
# goes for the route intent and RetroArch's credential handoff.
unset UMRK_RA_ACCOUNT_VERSION UMRK_RA_ACCOUNT_STATE UMRK_RA_ACCOUNT_USERNAME \
    UMRK_RA_ACCOUNT_PASSWORD UMRK_RA_ACCOUNT_REVISION UMRK_FLYCAST_RA_ROUTE
scrub_retroarch_credentials
if [ -n "$umrk_stale_ra_username$umrk_stale_ra_password" ]; then
    log "RetroArch achievement credentials were set for this launch; dropped"
fi

if [ "$#" -ne 1 ]; then
    log "usage: $0 ROM"
    exit 2
fi

ROM_PATH="$1"
if [ ! -f "$ROM_PATH" ]; then
    log "Flycast ROM not found: $ROM_PATH"
    exit 1
fi

: "${PLATFORM:=mlp1}"
: "${SDCARD_PATH:=/mnt/sdcard}"
: "${USERDATA_PATH:=$SDCARD_PATH/.userdata/$PLATFORM}"
: "${LOGS_PATH:=$USERDATA_PATH/logs}"
: "${BIOS_PATH:=$SDCARD_PATH/BIOS}"
: "${SAVES_PATH:=$SDCARD_PATH/Saves}"
: "${STATES_PATH:=$SDCARD_PATH/States}"
: "${CHEATS_PATH:=$SDCARD_PATH/Cheats}"
: "${UMRK_RUNTIME_PATH:=${TMPDIR:-/tmp}/jawaka-runtime}"

APP_STATE_ROOT="$USERDATA_PATH/flycast"
CONFIG_HOME="$APP_STATE_ROOT/config"
CACHE_HOME="$APP_STATE_ROOT/cache"
HOME_DIR="$APP_STATE_ROOT/home"
CONFIG_DIR="$CONFIG_HOME/flycast"
# Keep the established emulator-directory casing. The MLP1 SD card is FAT32:
# creating "flycast" fails when the existing "Flycast" directory is present,
# while Linux path lookup on the mount still requires the displayed casing.
SAVE_ROOT="$SAVES_PATH/Flycast"
STATE_SAVE_ROOT="$STATES_PATH/Flycast"
DATA_HOME="$SAVE_ROOT/xdg"
DATA_DIR="$DATA_HOME/flycast"
LOG_DIR="$LOGS_PATH/flycast"
LOG_FILE="$LOG_DIR/flycast.log"
RUNTIME_DIR="$UMRK_RUNTIME_PATH/flycast"

mkdir -p "$CONFIG_DIR/mappings" "$DATA_DIR" "$CACHE_HOME" "$HOME_DIR" \
    "$SAVE_ROOT" "$STATE_SAVE_ROOT" "$LOG_DIR" "$RUNTIME_DIR"

if [ ! -f "$CONFIG_DIR/emu.cfg" ]; then
    cp "$ROOT_DIR/defaults/emu.cfg" "$CONFIG_DIR/emu.cfg"
fi
if [ ! -f "$CONFIG_DIR/mappings/SDL_Leaf Gamepad.cfg" ]; then
    cp "$ROOT_DIR/defaults/SDL_Leaf Gamepad.cfg" \
        "$CONFIG_DIR/mappings/SDL_Leaf Gamepad.cfg"
fi

# Resolve the Wayland socket to an absolute path before XDG_RUNTIME_DIR moves
# to Flycast's own runtime folder below.
case "${WAYLAND_DISPLAY:-wayland-0}" in
    /*) ;;
    *) export WAYLAND_DISPLAY="${XDG_RUNTIME_DIR:-/run}/${WAYLAND_DISPLAY:-wayland-0}" ;;
esac

export HOME="$HOME_DIR"
export XDG_CONFIG_HOME="$CONFIG_HOME"
export XDG_DATA_HOME="$DATA_HOME"
export XDG_CACHE_HOME="$CACHE_HOME"
export XDG_RUNTIME_DIR="$RUNTIME_DIR"
export TMPDIR="$RUNTIME_DIR"

# The OS's SDL picks its own audio driver (ALSA, whose default device is
# PulseAudio's plugin, configured by PulseAudio's client.conf).
export SDL_VIDEODRIVER=wayland
# Leaf says which screen the game is on (LEAF_DISPLAY_*, set by jawakad; unset
# means the built-in panel). On a TV, use the launcher's TV mode instead of the
# default panel size.
DISPLAY_IS_TV=0
DISPLAY_W=""
DISPLAY_H=""
if [ "${LEAF_DISPLAY_OUTPUT:-panel}" = hdmi ]; then
    DISPLAY_IS_TV=1
    display_size="${LEAF_DISPLAY_MODE%%@*}"
    case "$display_size" in
        *x*)
            DISPLAY_W="${display_size%%x*}"
            DISPLAY_H="${display_size#*x}"
            case "$DISPLAY_W:$DISPLAY_H" in
                *[!0-9:]*|:*|*:) DISPLAY_W=""; DISPLAY_H="" ;;
            esac
            ;;
    esac
fi

validate_virtual_path() {
    case "$2" in
        *','*|*';'*|*$'\n'*)
            log "Flycast $1 path contains an unsupported config delimiter: $2"
            exit 1
            ;;
    esac
}

validate_virtual_path BIOS_PATH "$BIOS_PATH"
validate_virtual_path SAVES_PATH "$SAVE_ROOT"
validate_virtual_path STATES_PATH "$STATE_SAVE_ROOT"
validate_virtual_path CHEATS_PATH "$CHEATS_PATH"
validate_virtual_path CONFIG_DIR "$CONFIG_DIR"

config_override=""
append_override() {
    if [ -n "$config_override" ]; then
        config_override="$config_override,$1"
    else
        config_override="$1"
    fi
}

# These are MLP1 safety/runtime invariants. Performance choices such as
# AutoSkipFrame and audio buffer size remain user/per-game configurable.
append_override "audio:backend=sdl2"
append_override "config:pvr.rend=0"
append_override "config:rend.PerStripSorting=yes"
append_override "config:rend.Resolution=480"
# Older beta cards hold rend.Rotate90 = yes in emu.cfg, so keep overriding it
# to no at each launch to keep the picture upright.
append_override "config:rend.Rotate90=no"
if [ "$DISPLAY_IS_TV" = 1 ]; then
    if [ -n "$DISPLAY_W" ]; then
        append_override "window:width=$DISPLAY_W"
        append_override "window:height=$DISPLAY_H"
    fi
    # HDMI Output Stretch fills the TV, as it does for the launcher and
    # RetroArch. In 4:3 the player's own stretch setting stands.
    if [ "${LEAF_DISPLAY_ASPECT:-4:3}" = stretch ]; then
        append_override "config:rend.ScreenStretching=134"
    fi
else
    append_override "window:width=${CAT_WINDOW_WIDTH:-960}"
    append_override "window:height=${CAT_WINDOW_HEIGHT:-720}"
fi
append_override "config:rend.ThreadedRendering=yes"
append_override "config:rend.vsync=yes"
append_override "config:Dreamcast.BiosPath=$BIOS_PATH/dc"
append_override "config:Dreamcast.VMUPath=$SAVE_ROOT"
append_override "config:Dreamcast.SavePath=$SAVE_ROOT"
append_override "config:Dreamcast.SavestatePath=$STATE_SAVE_ROOT"
append_override "config:Dreamcast.MappingsPath=$CONFIG_DIR/mappings"
append_override "config:Dreamcast.CheatPath=$CHEATS_PATH"
append_override "config:rend.ShowFPS=no"

# Jawaka freezes a controller roster for each launch and exports it in
# SDL_JOYSTICK_DEVICE as colon-separated event paths in player order --
# wireless pads first, the calibrated Leaf Gamepad last -- backed by a private
# /dev/input holding exactly those devices. Roster slot N is SDL joystick N, so
# bind them straight through to Dreamcast ports 0-3. The calibrated pad is only
# index 0 when no wireless controller is connected, so it must not be assumed.
# Everything at or beyond the roster count is detached, leaving unused Maple
# ports empty rather than letting a stray device acquire one.
roster_count=""
if [ -n "${SDL_JOYSTICK_DEVICE:-}" ]; then
    roster_count="$(printf '%s' "$SDL_JOYSTICK_DEVICE" | awk -F: '{ print NF }')"
elif [ -n "${JAWAKA_INPUT_ROSTER_COUNT:-}" ]; then
    roster_count="$JAWAKA_INPUT_ROSTER_COUNT"
fi

if [ -n "$roster_count" ]; then
    case "$roster_count" in
        ''|*[!0-9]*)
            log "invalid Jawaka input roster count: $roster_count"
            exit 1
            ;;
    esac
    if [ "$roster_count" -lt 1 ]; then
        log "empty Jawaka input roster"
        exit 1
    fi
    if [ "$roster_count" -gt 4 ]; then
        roster_count=4
    fi
    joystick_index=0
    while [ "$joystick_index" -lt 16 ]; do
        if [ "$joystick_index" -lt "$roster_count" ]; then
            append_override "input:maple_sdl_joystick_${joystick_index}=${joystick_index}"
        else
            append_override "input:maple_sdl_joystick_${joystick_index}=-1"
        fi
        joystick_index=$((joystick_index + 1))
    done
elif [ -n "${JAWAKA_RETROARCH_JOYPAD_INDEX:-}" ]; then
    case "$JAWAKA_RETROARCH_JOYPAD_INDEX" in
        *[!0-9]*)
            log "invalid Jawaka virtual joypad index: $JAWAKA_RETROARCH_JOYPAD_INDEX"
            exit 1
            ;;
    esac
    if [ "$JAWAKA_RETROARCH_JOYPAD_INDEX" -gt 15 ]; then
        log "Jawaka virtual joypad index is out of range: $JAWAKA_RETROARCH_JOYPAD_INDEX"
        exit 1
    fi
    joystick_index=0
    while [ "$joystick_index" -lt "$JAWAKA_RETROARCH_JOYPAD_INDEX" ]; do
        append_override "input:maple_sdl_joystick_${joystick_index}=-1"
        joystick_index=$((joystick_index + 1))
    done
    append_override "input:maple_sdl_joystick_${JAWAKA_RETROARCH_JOYPAD_INDEX}=0"
fi

# FLYCAST_CONFIG_OVERRIDES belongs to explicit developer probes
# (scripts/probe-port-mlp1.sh sets FLYCAST_PROBE=1); a normal launch ignores
# it. A Leaf-managed launch never lets it steer achievements: an override of
# the host, Hardcore or the account would bypass the session route.
if [ "${FLYCAST_PROBE:-0}" = "1" ]; then
    append_override "config:rend.ShowFPS=yes"
    if [ -n "${FLYCAST_CONFIG_OVERRIDES:-}" ]; then
        if [ -n "$umrk_ra_set_version$umrk_route_set" ] &&
                printf ',%s' "$FLYCAST_CONFIG_OVERRIDES" |
                    grep -Eqi ',[[:space:]]*achievements:'; then
            log "ignoring FLYCAST_CONFIG_OVERRIDES: a Leaf-managed launch cannot override achievement settings"
        else
            append_override "$FLYCAST_CONFIG_OVERRIDES"
        fi
    fi
elif [ -n "${FLYCAST_CONFIG_OVERRIDES:-}" ]; then
    log "ignoring FLYCAST_CONFIG_OVERRIDES outside a developer probe"
fi
unset FLYCAST_PROBE FLYCAST_CONFIG_OVERRIDES

cd "$ROOT_DIR"
# LOG-SAFE-1. The Flycast log lives on the same FAT card as the session log, so
# this redirect gets the same treatment: prove the file can take a real byte,
# then either log there or log nowhere, but never fail the launch on it.
if : >"$LOG_FILE" 2>/dev/null && leaf_log_probe >>"$LOG_FILE"; then
    exec >>"$LOG_FILE" 2>&1
else
    exec >/dev/null 2>&1
fi
restore_ra_account_snapshot
exec "$ROOT_DIR/bin/flycast" \
    -config "$config_override" \
    "$ROM_PATH"
