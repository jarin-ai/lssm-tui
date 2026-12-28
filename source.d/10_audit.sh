# shellcheck shell=bash
# ==============================================================================
# AUDIT LOGGING
# ==============================================================================

# Check that LOG_FILE can be written, creating it and its folder if needed.
# Inputs: none
# Outputs: sets an error status if it cannot be written
# Returns: 0
audit__check_log() {
    if (( _CLI_NO_LOG == 1 )); then
        return 0
    fi

    local log_dir=""
    util__dirname "$LOG_FILE" log_dir
    if mkdir -p "$log_dir" 2>/dev/null && : 2>/dev/null >> "$LOG_FILE"; then
        util__give_to_user "$LOG_FILE"
    else
        state__set_status "Status: Error: Cannot write the audit log ${LOG_FILE}" error
    fi
}

# Append a structured audit entry to LOG_FILE unless logging is disabled.
# Inputs: $1=action, $2=target, $3=result, $4=details (optional)
# Outputs: appends line to LOG_FILE
# Returns: 0
audit__log() {
    # A quote inside a value must not end it, or the value could fake the fields after it
    local -a fields=("$1" "$2" "$3" "${4:-}")
    fields=("${fields[@]//\\/\\\\}")
    fields=("${fields[@]//\"/\\\"}")

    if (( _CLI_NO_LOG == 1 )); then
        return 0
    fi

    local timestamp="" log_dir=""
    util__dirname "$LOG_FILE" log_dir
    mkdir -p "$log_dir" 2>/dev/null || return 0
    printf -v timestamp '%(%Y-%m-%d %H:%M:%S)T' -1
    printf '[%s] ACTION="%s" TARGET="%s" RESULT="%s" DETAILS="%s"\n' \
        "$timestamp" "${fields[@]}" 2>/dev/null >> "$LOG_FILE" || true
    util__give_to_user "$LOG_FILE"
}
