# shellcheck shell=bash
# ==============================================================================
# TERMINAL STATE, CLEANUP & AUDIT LOGGING
# ==============================================================================

_TERM_ORIG_STTY=""
_TERM_ALT_SCREEN_ACTIVE=0
_TERM_ERR_FILE=""
_TERM_ORIG_STDERR_FD=""
_TERM_STDERR_REDIRECTED=0

_term__alt_enter() {
    tput smcup 2>/dev/null || printf '\033[?1049h' || true
}

_term__alt_exit() {
    tput rmcup 2>/dev/null || printf '\033[?1049l' || true
}

_term__cursor_hide() {
    tput civis 2>/dev/null || printf '\033[?25l' || true
}

_term__cursor_show() {
    tput cnorm 2>/dev/null || printf '\033[?25h' || true
}

# Read single keys without echo. Ctrl+Z would leave the shell with the screen of the app and
# no cursor, so it is off as long as the app runs.
_term__raw_input() {
    stty -icanon -echo min 1 time 0 susp undef 2>/dev/null || true
}

# Query terminal size.
# Inputs: none
# Outputs: updates STATE_TERM_LINES and STATE_TERM_COLS
# Returns: 0
term__refresh_size() {
    read -r STATE_TERM_LINES STATE_TERM_COLS <<< "$(stty size 2>/dev/null)" || true
    # Some terminals, such as a serial console, do not know their size and report 0
    if (( STATE_TERM_LINES <= 0 || STATE_TERM_COLS <= 0 )); then
        STATE_TERM_LINES=24
        STATE_TERM_COLS=80
    fi
    STATE_SCREEN_DIRTY=1
}

# Capture terminal settings, buffer stderr, and enter alternate screen buffer.
# Must only be called after main has checked that stdin and stdout are a terminal.
# Inputs: none
# Outputs: modifies terminal state and stderr FD
# Returns: 0
term__enter_tui_mode() {
    _TERM_ORIG_STTY=$(stty -g 2>/dev/null || true)

    # Buffer stderr while inside the alternate screen so crash messages survive rmcup
    if [[ -t 2 ]]; then
        _TERM_ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/service_manager_err.XXXXXX" 2>/dev/null || true)
        if [[ -n "$_TERM_ERR_FILE" ]]; then
            exec {_TERM_ORIG_STDERR_FD}>&2
            exec 2>"$_TERM_ERR_FILE"
            _TERM_STDERR_REDIRECTED=1
        fi
    fi

    _term__alt_enter
    _term__cursor_hide
    _TERM_ALT_SCREEN_ACTIVE=1

    # Non-Canonical Terminal Input: Preserve newline translation
    _term__raw_input

    term__refresh_size
}

# Run a command on an empty screen with cooked terminal settings and visible cursor, then restore raw TUI mode.
# Inputs: $@=command and arguments
# Outputs: command stdout/stderr
# Returns: command's exit code
term__with_cooked_terminal() {
    local restore_stderr=0
    if [[ -t 0 && -t 1 ]]; then
        if [[ -n "$_TERM_ORIG_STTY" ]]; then
            stty "$_TERM_ORIG_STTY" susp undef 2>/dev/null || stty icanon echo 2>/dev/null || true
        else
            stty icanon echo 2>/dev/null || true
        fi
        _term__cursor_show
        # Restore stderr only when stdout is a tty (preserve caller redirections like 2>&1)
        if (( _TERM_STDERR_REDIRECTED == 1 )) && [[ -n "$_TERM_ERR_FILE" ]]; then
            exec 2>&"${_TERM_ORIG_STDERR_FD}" || true
            restore_stderr=1
        fi
    fi

    printf '%s%s' "$TERM_CURSOR_HOME" "$TERM_CLEAR_SCREEN"
    # shellcheck disable=SC2034
    STATE_SCREEN_DIRTY=1
    local exit_code=0
    # Ctrl+C must stop only the command, not the whole app
    trap ':' INT
    "$@" || exit_code=$?
    trap 'exit 130' INT

    if (( restore_stderr == 1 )) && [[ -n "$_TERM_ERR_FILE" ]]; then
        exec 2>>"$_TERM_ERR_FILE" || true
    fi

    if [[ -t 0 && -t 1 ]]; then
        _term__raw_input
        _term__cursor_hide
        # Drop keys pressed while the command ran. An extra [Enter] would repeat the action.
        while IFS= read -rsn1 -t 0.01 _; do :; done
    fi

    return "$exit_code"
}

# Restore the terminal and stderr. Runs from the EXIT trap.
# Inputs: $1=exit_code (optional, defaults to 0)
# Outputs: buffered stderr diagnostics on non-zero exit
# Returns: 0
term__cleanup() {
    local exit_code="${1:-0}"

    if [[ -t 0 && -t 1 ]] && (( _TERM_ALT_SCREEN_ACTIVE == 1 )); then
        _term__cursor_show
        _term__alt_exit
        if [[ -n "$_TERM_ORIG_STTY" ]]; then
            stty "$_TERM_ORIG_STTY" 2>/dev/null || true
        else
            stty icanon echo 2>/dev/null || true
        fi
        _TERM_ALT_SCREEN_ACTIVE=0
    fi

    # Restore original stderr before emitting any buffered crash diagnostics
    if (( _TERM_STDERR_REDIRECTED == 1 )); then
        exec 2>&"${_TERM_ORIG_STDERR_FD}" || true
        exec {_TERM_ORIG_STDERR_FD}>&- || true
        _TERM_STDERR_REDIRECTED=0
    fi

    if (( exit_code != 0 )) && [[ -n "$_TERM_ERR_FILE" && -s "$_TERM_ERR_FILE" ]]; then
        local err_line=""
        while IFS= read -r err_line || [[ -n "$err_line" ]]; do
            printf '%s\n' "$err_line" >&2
        done < "$_TERM_ERR_FILE"
    fi

    if [[ -n "$_TERM_ERR_FILE" ]]; then
        rm -f "$_TERM_ERR_FILE" 2>/dev/null || true
        _TERM_ERR_FILE=""
    fi

    return 0
}

# Append a structured audit entry to LOG_FILE unless logging is disabled.
# Inputs: $1=action, $2=target, $3=result, $4=details (optional)
# Outputs: appends line to LOG_FILE
# Returns: 0
audit__log() {
    local action="$1"
    local target="$2"
    local result="$3"
    local details="${4:-}"

    if (( _CLI_NO_LOG == 1 )); then
        return 0
    fi

    local timestamp="" log_dir=""
    util__dirname "$LOG_FILE" log_dir
    mkdir -p "$log_dir" 2>/dev/null || return 0
    printf -v timestamp '%(%Y-%m-%d %H:%M:%S)T' -1
    printf '[%s] ACTION="%s" TARGET="%s" RESULT="%s" DETAILS="%s"\n' \
        "$timestamp" "$action" "$target" "$result" "$details" 2>/dev/null >> "$LOG_FILE" || true
    util__give_to_user "$LOG_FILE"
}
