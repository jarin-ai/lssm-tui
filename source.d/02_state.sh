# shellcheck shell=bash disable=SC2034
# ==============================================================================
# STATE MANAGEMENT, DATA STRUCTURES & SHARED UTILITIES
# ==============================================================================

# --- Service & Script Data State ---
STATE_VISIBLE_SERVICES=()
STATE_SYSTEMCTL_SERVICES=()   # Loaded from systemctl list-unit-files
STATE_USER_SERVICES=()      # Loaded from config file (pinned services)
STATE_PINNED_COUNT=0        # Number of pinned services at top of STATE_VISIBLE_SERVICES

declare -A STATE_SVC_ACTIVE
declare -A STATE_SVC_UNIT
declare -A STATE_SVC_DESC
declare -A STATE_SVC_PID
declare -A STATE_CPU_USAGE
declare -A STATE_MEM_USAGE

STATE_CURRENT_VIEW="services"    # "services" or "scripts"
STATE_SCRIPTS_NAMES=()           # Script names defined in scripts.conf
STATE_SCRIPTS_PATHS=()           # Paths to .sh files, parallel to STATE_SCRIPTS_NAMES
STATE_VISIBLE_SCRIPTS=()         # Indices of scripts matching search query
STATE_SCRIPTS_ROW=0              # Selected row in scripts view
STATE_SCRIPTS_SCROLL_OFFSET=0    # Viewport scrolling offset for scripts

# --- UI Navigation & Viewport State ---
STATE_FOCUS_AREA="list"      # "list" or "action_bar" (the action bar)
STATE_ACTION_BAR_BTN=0                  # Selected action bar button, one of BTN_*
STATE_SERVICES_ROW=0             # Index within STATE_VISIBLE_SERVICES
STATE_SELECTED_BTN=0             # 0: [action1], 1: [restart], 2: [action2]
STATE_SERVICES_SCROLL_OFFSET=0            # Viewport scrolling offset
STATE_INFO_MODE=0                # 0: Description, 1: Live CPU/Memory
STATE_HELP_MODE=0                # 0: Normal service list, 1: Keybinding cheat sheet
STATE_HELP_SCROLL_OFFSET=0       # Scrolling offset for keybinding cheat sheet
STATE_SEARCH_MODE=0              # 0: Idle, 1: Active query typing
STATE_SEARCH_QUERY=""            # Current search string
STATE_CURRENT_STATUS="Status: Ready."
STATE_STATUS_LEVEL="info"        # "info", "ok" or "error", sets the color of the status

# --- Terminal Dimensions ---
STATE_TERM_LINES=24
STATE_TERM_COLS=80
STATE_SCREEN_DIRTY=1             # 1: something else was on screen, clear it before the next frame

# --- Shared Pure-Bash Utilities ---

# Trim leading and trailing whitespace from a variable in place.
# Inputs: $1=nameref to string variable
# Outputs: modifies referenced variable in place
# Returns: 0
util__trim() {
    local -n _ut_var="$1"
    _ut_var="${_ut_var#"${_ut_var%%[![:space:]]*}"}"
    _ut_var="${_ut_var%"${_ut_var##*[![:space:]]}"}"
}

# Compute the directory component of a path in pure Bash.
# Inputs: $1=file path, $2=nameref to output string
# Outputs: sets referenced variable to parent directory
# Returns: 0
util__dirname() {
    local _ud_path="$1"
    local -n _ud_out="$2"

    if [[ "$_ud_path" == */* ]]; then
        _ud_out="${_ud_path%/*}"
        if [[ -z "$_ud_out" ]]; then
            _ud_out="/"
        fi
    else
        _ud_out="."
    fi
}

# Pad or cut text to a fixed number of characters. printf %-Ns counts bytes, so it
# misaligns text with accents.
# shortcut: every character counts as one column, handle wide ones (CJK, emoji) if someone needs them
# Inputs: $1=nameref to output string, $2=text, $3=width
# Outputs: sets referenced variable
# Returns: 0
util__pad() {
    local -n _up_out="$1"
    local _up_text="${2:0:$3}"
    printf -v _up_out '%s%*s' "$_up_text" "$(( $3 - ${#_up_text} ))" ""
}

# Take the first line of an error text, without the script and line number that Bash puts
# before "sudo: command not found".
# Inputs: $1=nameref to output string, $2=error text of systemctl or sudo
# Outputs: sets referenced variable
# Returns: 0
util__first_error() {
    local -n _ufe_out="$1"
    _ufe_out="${2%%$'\n'*}"
    _ufe_out="${_ufe_out/#*: sudo: /sudo: }"
    _ufe_out="${_ufe_out/#*: systemctl: /systemctl: }"
}

# Replace a file with the given lines, creating its folder if needed. The new content is
# written next to the file and then renamed, so a failed write leaves the old file intact.
# Inputs: $1=file path, $2...=lines
# Outputs: writes the file; a symlink stays and its target is replaced
# Returns: 0 if written, 1 otherwise
util__write_lines() {
    local file="" dir="" tmp=""
    file=$(realpath -m -- "$1" 2>/dev/null) || return 1
    shift
    util__dirname "$file" dir
    mkdir -p -- "$dir" 2>/dev/null || true
    [[ ! -d "$file" ]] || return 1
    [[ ! -e "$file" || -w "$file" ]] || return 1

    tmp="${file}.tmp.$$"
    if [[ ! -w "$dir" ]]; then
        tmp="$file"    # No new file can be created here, so the only way is to write in place
    elif [[ -e "$file" ]]; then
        cp -p -- "$file" "$tmp" 2>/dev/null || { rm -f -- "$tmp"; return 1; }    # Keeps owner and permissions
    fi

    if (( $# == 0 )); then
        : 2>/dev/null > "$tmp"
    else
        printf '%s\n' "$@" 2>/dev/null > "$tmp"
    fi || { [[ "$tmp" == "$file" ]] || rm -f -- "$tmp"; return 1; }
    [[ "$tmp" == "$file" ]] || mv -f -- "$tmp" "$file" 2>/dev/null || { rm -f -- "$tmp"; return 1; }
}

# Under sudo, give a root-owned file and its folders in the user's home back to the user.
# Without this, a later run without sudo could not write them.
# Inputs: $1=file path
# Outputs: changes ownership of paths inside REAL_HOME only
# Returns: 0
util__give_to_user() {
    local path="$1"
    if (( EUID != 0 )) || [[ -z "${SUDO_UID:-}" || -z "${SUDO_GID:-}" || "$path" == */../* ]]; then
        return 0
    fi
    while [[ "$path" == "$REAL_HOME"/* ]]; do
        if [[ -O "$path" ]]; then
            chown -h "${SUDO_UID}:${SUDO_GID}" "$path" 2>/dev/null || true
        fi
        path="${path%/*}"
    done
}

# Compute clamped list height [5, 15] from terminal row count.
# Inputs: $1=terminal lines, $2=nameref to output integer
# Outputs: sets referenced variable to clamped row count
# Returns: 0
util__clamp_list_rows() {
    local _uc_term_lines="$1"
    local -n _uc_rows="$2"

    _uc_rows=$(( _uc_term_lines - 15 ))
    if (( _uc_rows < 5 )); then
        _uc_rows=5
    elif (( _uc_rows > 15 )); then
        _uc_rows=15
    fi
}

# Move a scroll offset so that the selected row is visible and the list has no empty space below it.
# Inputs: $1=nameref to scroll offset, $2=selected row, $3=total rows, $4=visible rows
# Outputs: modifies referenced variable in place
# Returns: 0
util__scroll_to() {
    local -n _us_offset="$1"

    if (( $2 < _us_offset )); then
        _us_offset=$2
    elif (( $2 >= _us_offset + $4 )); then
        _us_offset=$(( $2 - $4 + 1 ))
    fi
    if (( _us_offset > $3 - $4 )); then
        _us_offset=$(( $3 - $4 ))
    fi
    if (( _us_offset < 0 )); then
        _us_offset=0
    fi
}

# Keep the cursor on the same item after its list changed, or at least inside the list.
# Inputs: $1=nameref to row, $2=nameref to list, $3=item that was selected before the change
# Outputs: modifies the referenced row in place
# Returns: 0
util__keep_selection() {
    local -n _uk_row="$1"
    local -n _uk_list="$2"

    local _uk_i=0
    for _uk_i in "${!_uk_list[@]}"; do
        if [[ "${_uk_list[_uk_i]}" == "$3" ]]; then
            _uk_row=$_uk_i
            return 0
        fi
    done

    if (( _uk_row >= ${#_uk_list[@]} )); then
        _uk_row=$(( ${#_uk_list[@]} > 0 ? ${#_uk_list[@]} - 1 : 0 ))
    fi
}

# Return 0 if any of the texts contains the search query (case-insensitive), 1 otherwise.
# Inputs: $@=texts (reads STATE_SEARCH_QUERY, an empty one matches everything)
# Outputs: none
# Returns: 0 if a text matches, 1 otherwise
state__matches_search() {
    local text=""
    for text in "$@"; do
        [[ "${text,,}" != *"${STATE_SEARCH_QUERY,,}"* ]] || return 0
    done
    return 1
}

# Set the bottom status bar message.
# Inputs: $1=status text, $2=level: info, ok or error (optional, defaults to info)
# Outputs: updates STATE_CURRENT_STATUS and STATE_STATUS_LEVEL
# Returns: 0
state__set_status() {
    STATE_CURRENT_STATUS="$1"
    STATE_STATUS_LEVEL="${2:-info}"
}

# Return 0 if the frame does not fit into the terminal, 1 otherwise.
# Inputs: none (reads STATE_TERM_LINES, STATE_TERM_COLS)
# Outputs: none
# Returns: 0 if too small, 1 otherwise
state__is_term_too_small() {
    (( STATE_TERM_LINES < MIN_TERM_LINES || STATE_TERM_COLS < MIN_TERM_COLS ))
}

# Return 0 if the active view's visible list is empty, 1 otherwise.
# Inputs: none (reads STATE_CURRENT_VIEW, STATE_VISIBLE_SCRIPTS, STATE_VISIBLE_SERVICES)
# Outputs: none
# Returns: 0 if empty, 1 if non-empty
state__is_current_list_empty() {
    if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        (( ${#STATE_VISIBLE_SCRIPTS[@]} == 0 ))
    else
        (( ${#STATE_VISIBLE_SERVICES[@]} == 0 ))
    fi
}
