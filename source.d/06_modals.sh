# shellcheck shell=bash
# ==============================================================================
# MODALS, PROMPTS & SERVICE ACTIONS
# ==============================================================================

_modals__do_confirm() {
    local prompt_msg="$1"

    ui__print_box_top
    ui__print_box_line "  CONFIRMATION REQUIRED" "$COLOR_WARN$COLOR_BOLD"
    ui__print_box_divider
    ui__print_box_line "  ${prompt_msg}" "$COLOR_TEXT$COLOR_BOLD"
    ui__print_box_line "  Type 'y' and press [Enter] to confirm, or just press [Enter] to cancel." "$COLOR_MUTED"
    ui__print_box_bottom

    printf '\n%s%s%s ' "$COLOR_WARN" "  Confirmation [y/N]: " "$COLOR_RESET"
    local resp=""
    ui__read_line resp || return 1
    [[ "$resp" =~ ^[yY]([eE][sS])?$ ]]
}

# Prompt the user for interactive confirmation inside a cooked terminal modal.
# Inputs: $1=confirmation prompt message
# Outputs: modal UI on stdout
# Returns: 0 if confirmed, 1 if cancelled
modals__confirm_prompt() {
    local prompt_msg="$1"
    term__with_cooked_terminal _modals__do_confirm "$prompt_msg"
}

# Show the output of a command and wait for [Enter].
# Inputs: $1=title, $2...=command and its arguments
_modals__do_view() {
    ui__print_box_top
    ui__print_box_line "  $1" "$COLOR_TITLE$COLOR_BOLD"
    ui__print_box_divider

    "${@:2}" 2>&1 || true

    printf '\n'
    ui__wait_modal_footer "  Press [Enter] to return to service manager..."
}

# Display recent journalctl logs for a service in a modal.
# Inputs: $1=service name
# Outputs: log viewer modal on stdout
# Returns: 0
modals__show_logs() {
    term__with_cooked_terminal _modals__do_view "Journalctl Audit Logs: $1 (Last 30 lines)" \
        journalctl -u "$1" -n 30 --no-pager
}

# Display systemctl status output for a service in a modal.
# Inputs: $1=service name
# Outputs: status viewer modal on stdout
# Returns: 0
modals__show_status() {
    term__with_cooked_terminal _modals__do_view "Systemctl Status Inspection: $1" \
        systemctl status --no-pager -- "$1"
}

# Only the command output is captured here, not the whole cooked-terminal call:
# inside $(...) stdout is no terminal, so the cooked settings would be skipped.
_modals__do_systemctl_action() {
    local action="$1"
    local svc="$2"
    local -n _mdsa_output="$3"

    printf '  Running: systemctl %s %s\n\n' "$action" "$svc"
    if (( EUID == 0 )); then
        _mdsa_output=$(systemctl "$action" -- "$svc" 2>&1)
    else
        _mdsa_output=$(sudo systemctl "$action" -- "$svc" 2>&1)
    fi || return $?

    # systemctl enable returns 0 also when the service has no install settings and nothing changed
    if [[ "$action" == "enable" && "$(systemctl is-enabled -- "$svc" 2>/dev/null)" == "static" ]]; then
        _mdsa_output="'${svc}' has no install settings, so it cannot be enabled."
        return 1
    fi
}

# Execute a systemctl lifecycle action (start/stop/restart/enable/disable) with audit logging.
# Inputs: $1=service name, $2=action
# Outputs: updates status bar, audit log, and refreshes service data
# Returns: 0
modals__execute_service_action() {
    local svc="$1"
    local action="$2"

    if [[ "$action" == "stop" || "$action" == "disable" ]]; then
        if ! modals__confirm_prompt "Are you sure you want to ${action} '${svc}'? [y/N]"; then
            state__set_status "Status: Action cancelled: '${action}' on '${svc}'."
            return 0
        fi
    fi

    local err_out=""
    local ret_code=0 status="" level=""
    term__with_cooked_terminal _modals__do_systemctl_action "$action" "$svc" err_out || ret_code=$?

    if (( ret_code == 0 )); then
        local past_part="${action%e}ed"
        if [[ "$action" == "stop" ]]; then
            past_part="stopped"
        fi
        status="Status: Success: '${svc}' ${past_part}."
        # "Stopping 'x.service', but its triggering units are still active:", then one unit per line
        if [[ "$action" == "stop" && "$err_out" == *:$'\n'* ]]; then
            local units="${err_out#*:$'\n'}"
            status="Status: Success: '${svc}' stopped, but can be started by: ${units//$'\n'/ }"
        fi
        level=ok
        audit__log "$action" "$svc" "SUCCESS" "Executed ${action} on ${svc}"
    else
        if (( ret_code == 130 )); then
            err_out="Interrupted. Systemd may still finish the ${action} of '${svc}'."
        fi
        while [[ "$err_out" == Warning:*$'\n'* ]]; do
            err_out="${err_out#*$'\n'}"
        done
        local first_err=""
        util__first_error first_err "$err_out"
        status="Status: Error: ${first_err:-Failed to ${action} '${svc}' (exit code ${ret_code})}"
        level=error
        audit__log "$action" "$svc" "FAILURE" "${first_err:-exit code $ret_code}"
    fi

    # The result of the action matters more than an error of the refresh
    data__refresh || true
    state__set_status "$status" "$level"
}

# Prompt user and delete config/log files, then reload the lists.
# Inputs: none
# Outputs: removes CONFIG_FILE, SCRIPTS_CONFIG_FILE, and LOG_FILE (unless --no-log), refreshes state
# Returns: 0
modals__clear_config_logs() {
    local what="Config and log files"
    if (( _CLI_NO_LOG == 1 )); then
        what="Config files"
    fi

    if ! modals__confirm_prompt "Delete ${what,}? [y/N]"; then
        state__set_status "Status: Clear cancelled by user."
        return 0
    fi

    local -a files=("$CONFIG_FILE" "$SCRIPTS_CONFIG_FILE")
    if (( _CLI_NO_LOG == 0 )); then
        files+=("$LOG_FILE")
    fi

    local file="" failed=""
    for file in "${files[@]}"; do
        rm -f "$file" 2>/dev/null || failed+="${failed:+, }${file}"
    done

    data__load_services || true
    scripts__load || true
    data__refresh || true

    if [[ -n "$failed" ]]; then
        state__set_status "Status: Error: Cannot delete ${failed}" error
        audit__log "CLEAR" "CONFIG_AND_LOGS" "FAILURE" "Cannot delete ${failed}"
        return 0
    fi
    state__set_status "Status: ${what} deleted." ok
    audit__log "CLEAR" "CONFIG_AND_LOGS" "SUCCESS" "Deleted config and logs"
}
