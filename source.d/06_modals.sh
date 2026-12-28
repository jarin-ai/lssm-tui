# shellcheck shell=bash
# ==============================================================================
# MODALS & PROMPTS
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
