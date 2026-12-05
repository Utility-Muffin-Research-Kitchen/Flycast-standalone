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
# variables and unset it before anything runs: every helper below (cp, sed,
# sha256sum, awk, tr) inherits this process's environment, and the password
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
DEFAULTS_VERSION_FILE="$ROOT_DIR/defaults/config.version"
INSTALLED_VERSION_FILE="$CONFIG_DIR/.umrk-defaults-version"
LEGACY_V1_MAPPING_SHA256="f3ccd1c95c184463964299cc2803b3b8455d7a706b42492bb0a747747ad01e6f"
LEGACY_V3_MAPPING_SHA256="d17e7f403db37c5762857561f9ce4242f9123c9a92433e7988ba90114acc2b8c"
LEGACY_V4_MAPPING_SHA256="378c175613d93205237592dadb8156c0903839f784feb0eec60db0b171e689e3"
LEGACY_V5_MAPPING_SHA256="8b6f09f1945e435438610d9edd5d5491c0e6fd6c5800c00e22fa40d9803ea9a4"

if [ ! -f "$DEFAULTS_VERSION_FILE" ]; then
    log "Flycast package is missing defaults/config.version"
    exit 1
fi
DEFAULTS_VERSION="$(tr -d '[:space:]' <"$DEFAULTS_VERSION_FILE")"
case "$DEFAULTS_VERSION" in
    ''|*[!0-9]*)
        log "invalid Flycast defaults version: $DEFAULTS_VERSION"
        exit 1
        ;;
esac

mkdir -p "$CONFIG_DIR/mappings" "$DATA_DIR" "$CACHE_HOME" "$HOME_DIR" \
    "$SAVE_ROOT" "$STATE_SAVE_ROOT" "$LOG_DIR" "$RUNTIME_DIR"

if [ ! -f "$CONFIG_DIR/emu.cfg" ]; then
    cp "$ROOT_DIR/defaults/emu.cfg" "$CONFIG_DIR/emu.cfg"
fi
if [ ! -f "$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg" ]; then
    cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" \
        "$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg"
fi

# Leaf on its own OS (xylem) runs every game as a client of its Wayland
# compositor, and says so with LEAF_DISPLAY_SERVER=wayland; stock never sets
# it. The compositor owns the display and turns the picture for the panel, so
# Flycast draws upright at the launcher's size, as on a TV. Its socket is
# named by full path here, since XDG_RUNTIME_DIR moves to Flycast's own folder
# below. The pad there is the Leaf Gamepad: the Loong's buttons under another
# name, so it starts from the same mapping (a later mapping upgrade below has
# to cover both files).
DISPLAY_IS_WAYLAND=0
if [ "${LEAF_DISPLAY_SERVER:-}" = wayland ]; then
    DISPLAY_IS_WAYLAND=1
    case "${WAYLAND_DISPLAY:-wayland-0}" in
        /*) ;;
        *) export WAYLAND_DISPLAY="${XDG_RUNTIME_DIR:-/run}/${WAYLAND_DISPLAY:-wayland-0}" ;;
    esac
    if [ ! -f "$CONFIG_DIR/mappings/SDL_Leaf Gamepad.cfg" ]; then
        cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" \
            "$CONFIG_DIR/mappings/SDL_Leaf Gamepad.cfg"
    fi
fi

INSTALLED_VERSION=0
if [ -f "$INSTALLED_VERSION_FILE" ]; then
    INSTALLED_VERSION="$(tr -d '[:space:]' <"$INSTALLED_VERSION_FILE")"
    case "$INSTALLED_VERSION" in
        ''|*[!0-9]*)
            log "invalid installed Flycast defaults version: $INSTALLED_VERSION"
            exit 1
            ;;
    esac
fi

if [ "$INSTALLED_VERSION" -lt "$DEFAULTS_VERSION" ]; then
    # Version 2 changes the MLP1 Menu binding from Flycast's Exit action to its
    # native menu. Replace only the byte-identical version-1 mapping so user
    # controller customizations remain untouched.
    if [ "$INSTALLED_VERSION" -lt 2 ]; then
        mapping_file="$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg"
        mapping_sha="$(sha256sum "$mapping_file" | awk '{print $1}')"
        if [ "$mapping_sha" = "$LEGACY_V1_MAPPING_SHA256" ]; then
            cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" "$mapping_file"
        fi
    fi
    # Version 3 attaches the Jump Pack (Purupuru) to controller 1's second
    # expansion slot so Dreamcast games can rumble; slot 1 keeps its VMU, which
    # is how the hardware was normally used. emu.cfg is only seeded on a fresh
    # install, so without this an existing install would never gain rumble.
    #
    # Unlike the v2 mapping migration this cannot checksum the file -- Flycast
    # rewrites emu.cfg on exit, so it never matches a shipped hash. It therefore
    # rewrites the slot only when it still holds the old default (a VMU), and
    # cannot distinguish that from a user who deliberately chose a second VMU.
    # Anyone who wants two back can set it in Flycast's own Controls settings.
    if [ "$INSTALLED_VERSION" -lt 3 ] && [ -f "$CONFIG_DIR/emu.cfg" ]; then
        if grep -q '^device1.2 = 1$' "$CONFIG_DIR/emu.cfg"; then
            # Write-and-rename rather than sed -i: the in-place flag is not
            # portable (BSD sed needs a suffix argument), and this wrapper is
            # exercised on the host by the launch smoke test.
            emu_cfg_new="$CONFIG_DIR/emu.cfg.umrk-new"
            if sed 's/^device1.2 = 1$/device1.2 = 3/' \
                    "$CONFIG_DIR/emu.cfg" >"$emu_cfg_new"; then
                mv "$emu_cfg_new" "$CONFIG_DIR/emu.cfg"
            else
                rm -f "$emu_cfg_new"
            fi
        fi
    fi
    # Version 4 maps the MLP1 Select button to Dreamcast button D, which is
    # Flycast's Coin input for Atomiswave and Naomi. Replace only the exact
    # shipped v3 mapping so controller customizations remain untouched.
    if [ "$INSTALLED_VERSION" -lt 4 ]; then
        mapping_file="$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg"
        mapping_sha="$(sha256sum "$mapping_file" | awk '{print $1}')"
        if [ "$mapping_sha" = "$LEGACY_V3_MAPPING_SHA256" ]; then
            cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" "$mapping_file"
        fi
    fi
    # Version 5 maps L1 to Dreamcast button C as well as its normal trigger;
    # Atomiswave uses C for arcade button 3 (for example, MSlug6 Grenade).
    if [ "$INSTALLED_VERSION" -lt 5 ]; then
        mapping_file="$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg"
        mapping_sha="$(sha256sum "$mapping_file" | awk '{print $1}')"
        if [ "$mapping_sha" = "$LEGACY_V4_MAPPING_SHA256" ]; then
            cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" "$mapping_file"
        fi
    fi
    # Version 6 gives Dreamcast triggers their physical L2/R2 controls and
    # reserves L1/R1 for arcade buttons 3/6. Upgrade only the exact v5 map.
    if [ "$INSTALLED_VERSION" -lt 6 ]; then
        mapping_file="$CONFIG_DIR/mappings/SDL_Loong Gamepad.cfg"
        mapping_sha="$(sha256sum "$mapping_file" | awk '{print $1}')"
        if [ "$mapping_sha" = "$LEGACY_V5_MAPPING_SHA256" ]; then
            cp "$ROOT_DIR/defaults/SDL_Loong Gamepad.cfg" "$mapping_file"
        fi
    fi
    # Version 7 keeps one shared VMU per slot. Flycast v2.7 changed the
    # PerGameVmu default from no to yes, so after the upgrade every game saw a
    # blank per-game VMU and offered to create a new file while the player's
    # saves sat untouched in vmu_save_A1.bin. Pin the v2.6 behavior only when
    # emu.cfg has no PerGameVmu line; an explicit choice is left alone.
    if [ "$INSTALLED_VERSION" -lt 7 ] && [ -f "$CONFIG_DIR/emu.cfg" ] &&
            ! grep -q '^PerGameVmu = ' "$CONFIG_DIR/emu.cfg"; then
        emu_cfg_new="$CONFIG_DIR/emu.cfg.umrk-new"
        if awk '
                { print }
                $0 == "[config]" && !done { print "PerGameVmu = no"; done = 1 }
                END { if (!done) { print ""; print "[config]"; print "PerGameVmu = no" } }
            ' "$CONFIG_DIR/emu.cfg" >"$emu_cfg_new"; then
            mv "$emu_cfg_new" "$CONFIG_DIR/emu.cfg"
        else
            rm -f "$emu_cfg_new"
        fi
    fi
    printf '%s\n' "$DEFAULTS_VERSION" >"$INSTALLED_VERSION_FILE"
fi

export HOME="$HOME_DIR"
export XDG_CONFIG_HOME="$CONFIG_HOME"
export XDG_DATA_HOME="$DATA_HOME"
export XDG_CACHE_HOME="$CACHE_HOME"
export XDG_RUNTIME_DIR="$RUNTIME_DIR"
export TMPDIR="$RUNTIME_DIR"

if [ "$DISPLAY_IS_WAYLAND" = 1 ]; then
    # The OS's SDL picks its own audio driver: there it is ALSA, whose default
    # device is PulseAudio's plugin, and PulseAudio is found by its own
    # client.conf.
    export SDL_VIDEODRIVER=wayland
else
    export SDL_VIDEODRIVER=kmsdrm
    export SDL_KMSDRM_REQUIRE_DRM_MASTER=1
    export SDL_AUDIODRIVER=pulseaudio
    export PULSE_SERVER="${PULSE_SERVER:-unix:/tmp/pulse-socket}"
fi
# Leaf says which screen the game is on (LEAF_DISPLAY_*, set by jawakad; unset
# means the built-in panel). The panel is a portrait part mounted sideways, so
# the picture and the menus are rotated for it. A TV needs neither, and gets
# the launcher's TV mode instead of the 640x480 window in emu.cfg: TVs show
# some PC modes as black.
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
if [ "$DISPLAY_IS_TV" = 1 ] || [ "$DISPLAY_IS_WAYLAND" = 1 ]; then
    # The menu patch rotates whenever the variable exists, whatever its value.
    unset FLYCAST_UI_ROTATE_90
else
    export FLYCAST_UI_ROTATE_90=1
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
if [ "$DISPLAY_IS_TV" = 1 ]; then
    append_override "config:rend.Rotate90=no"
    if [ -n "$DISPLAY_W" ]; then
        append_override "window:width=$DISPLAY_W"
        append_override "window:height=$DISPLAY_H"
    fi
    # HDMI Output Stretch fills the TV, as it does for the launcher and
    # RetroArch. In 4:3 the player's own stretch setting stands.
    if [ "${LEAF_DISPLAY_ASPECT:-4:3}" = stretch ]; then
        append_override "config:rend.ScreenStretching=134"
    fi
elif [ "$DISPLAY_IS_WAYLAND" = 1 ]; then
    append_override "config:rend.Rotate90=no"
    append_override "window:width=${CAT_WINDOW_WIDTH:-960}"
    append_override "window:height=${CAT_WINDOW_HEIGHT:-720}"
else
    append_override "config:rend.Rotate90=yes"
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
# wireless pads first, the calibrated virtual Loong last -- backed by a private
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
