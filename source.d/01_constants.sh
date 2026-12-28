# shellcheck shell=bash disable=SC2034
# ==============================================================================
# CODE STYLE, COLOR DEFINITIONS & PATH CONSTANTS
# ==============================================================================

readonly COLOR_RESET=$'\e[0m'
readonly COLOR_BOLD=$'\e[1m'
readonly COLOR_PRIMARY=$'\e[38;5;39m'        # Vibrant Blue / Cyan
readonly COLOR_SECONDARY=$'\e[38;5;246m'     # Slate Grey
readonly COLOR_SUCCESS=$'\e[38;5;42m'        # Spring Green
readonly COLOR_ERROR=$'\e[38;5;196m'         # Bright Red
readonly COLOR_WARN=$'\e[38;5;214m'          # Amber / Orange
readonly COLOR_MUTED=$'\e[38;5;241m'         # Dark Grey / Inactive
readonly COLOR_HIGHLIGHT=$'\e[30;48;5;45m'   # Inverted High-Contrast Selection
readonly COLOR_ACCENT=$'\e[38;5;141m'        # Lavender / Purple
readonly COLOR_BORDER=$'\e[38;5;242m'        # Box Border Grey
readonly COLOR_TITLE=$'\e[1;38;5;229m'       # Bold Warm Ivory
readonly COLOR_TEXT=$'\e[38;5;253m'          # High-contrast Off-White

# Terminal Screen Control Escape Sequences
readonly TERM_CLEAR_SCREEN=$'\e[2J'
readonly TERM_CURSOR_HOME=$'\e[H'

# UTF-8 Box Drawing Characters
readonly BOX_TL="╭"
readonly BOX_TR="╮"
readonly BOX_BL="╰"
readonly BOX_BR="╯"
readonly BOX_H="─"
readonly BOX_V="│"
readonly BOX_ML="├"
readonly BOX_MR="┤"

# Buttons of the action bar, from left to right
readonly BTN_SERVICES=0
readonly BTN_SCRIPTS=1
readonly BTN_SEARCH=2
readonly BTN_CLEAR=3
readonly BTN_HELP=4

# Fixed Layout Dimensions
readonly INNER_WIDTH=76
readonly MIN_TERM_COLS=$(( INNER_WIDTH + 2 ))
readonly MIN_TERM_LINES=19    # 13 fixed rows, at least 5 list rows, 1 row for the cursor
_CONST_HBAR_PAD=""
printf -v _CONST_HBAR_PAD '%*s' "$INNER_WIDTH" ""
readonly HBAR="${_CONST_HBAR_PAD// /$BOX_H}"
unset _CONST_HBAR_PAD

# Resolve invoking user's home directory and initialize readonly path constants.
# Inputs: $1=config override, $2=log override, $3=scripts config override
# Outputs: sets readonly REAL_HOME, CONFIG_DIR, CONFIG_FILE, SCRIPTS_CONFIG_FILE, LOG_DIR, LOG_FILE
# Returns: 0
constants__init_paths() {
    local cfg_override="${1:-}"
    local log_override="${2:-}"
    local scripts_override="${3:-}"

    # Absolute paths, so that util__give_to_user can see which ones are in the user's home
    [[ -z "$cfg_override" ]] || cfg_override=$(realpath -ms -- "$cfg_override")
    [[ -z "$log_override" ]] || log_override=$(realpath -ms -- "$log_override")
    [[ -z "$scripts_override" ]] || scripts_override=$(realpath -ms -- "$scripts_override")

    local real_user="${SUDO_USER:-${USER:-}}"
    if [[ -z "$real_user" ]]; then
        real_user=$(id -un)
    fi

    local real_home=""
    local passwd_entry=""
    if passwd_entry=$(getent passwd "$real_user" 2>/dev/null); then
        IFS=: read -r _ _ _ _ _ real_home _ <<< "$passwd_entry"
    fi
    if [[ -z "$real_home" ]]; then
        real_home="$HOME"
    fi

    readonly REAL_HOME="$real_home"
    readonly CONFIG_DIR="${real_home}/.config/service_manager"
    readonly CONFIG_FILE="${cfg_override:-${CONFIG_DIR}/services.conf}"

    local cfg_dir=""
    util__dirname "$CONFIG_FILE" cfg_dir
    readonly SCRIPTS_CONFIG_FILE="${scripts_override:-${cfg_dir}/scripts.conf}"
    readonly LOG_DIR="${real_home}/.local/share/service_manager"
    readonly LOG_FILE="${log_override:-${LOG_DIR}/service_manager.log}"
}
