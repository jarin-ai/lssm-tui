#!/usr/bin/env bash
# ==============================================================================
# service_manager.sh - Systemd Service and Scripts Manager TUI
# Target: systemd-based Linux distributions
# ==============================================================================

set -euo pipefail

# ==============================================================================
# SOURCE MODULAR LIBRARIES
# ==============================================================================
# realpath: the app may be started through a symlink, e.g. from ~/bin
SCRIPT_DIR="$(realpath "${BASH_SOURCE[0]}")"
SCRIPT_DIR="${SCRIPT_DIR%/*}"

source "${SCRIPT_DIR}/source.d/00_cli.sh"
source "${SCRIPT_DIR}/source.d/01_constants.sh"
source "${SCRIPT_DIR}/source.d/02_state.sh"
source "${SCRIPT_DIR}/source.d/03_terminal.sh"
source "${SCRIPT_DIR}/source.d/04_data.sh"
source "${SCRIPT_DIR}/source.d/05_ui_helpers.sh"
source "${SCRIPT_DIR}/source.d/06_modals.sh"
source "${SCRIPT_DIR}/source.d/07_draw.sh"
source "${SCRIPT_DIR}/source.d/08_input.sh"
source "${SCRIPT_DIR}/source.d/09_scripts.sh"
source "${SCRIPT_DIR}/source.d/10_audit.sh"

# ==============================================================================
# CONTROLLER HELPERS & EVENT HANDLERS
# ==============================================================================

_sm__install_traps() {
    trap 'term__cleanup $? || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    # Only a flag: drawing from the trap would break a frame that is just being drawn
    trap '_INPUT_RESIZED=1' WINCH
}

# Text is cut and padded by characters. Without a UTF-8 locale Bash counts bytes, which breaks the
# frame. Not exported, so that scripts started from the app keep the locale of the user.
_sm__use_utf8() {
    local probe="─"
    (( ${#probe} == 1 )) || LC_ALL=C.UTF-8
}

# Move the focus to the action bar, on the button of the current view.
_sm__focus_action_bar() {
    STATE_FOCUS_AREA="system"
    if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        STATE_SYS_BTN=$BTN_SCRIPTS
    else
        STATE_SYS_BTN=$BTN_SERVICES
    fi
}

_sm__apply_search_filters() {
    data__filter_services
    scripts__filter
}

_sm__switch_view() {
    local target_view="$1"
    if [[ "$target_view" == "scripts" ]]; then
        STATE_CURRENT_VIEW="scripts"
        if scripts__load; then
            state__set_status "Status: Scripts view active."
        fi
    else
        STATE_CURRENT_VIEW="services"
        if data__refresh; then
            state__set_status "Status: Services view active. Systemd cache refreshed."
        fi
    fi
}

_sm__open_help_view() {
    STATE_HELP_MODE=1
    STATE_HELP_SCROLL_OFFSET=0
    STATE_SYS_BTN=$BTN_HELP
    STATE_FOCUS_AREA="system"
}

_sm__handle_search_key() {
    local key="$1"

    case "$key" in
        ENTER|TAB)
            STATE_SEARCH_MODE=0
            if state__is_current_list_empty; then
                STATE_FOCUS_AREA="system"
            else
                STATE_FOCUS_AREA="list"
            fi
            ;;
        ESC)
            STATE_SEARCH_MODE=0
            STATE_SEARCH_QUERY=""
            _sm__apply_search_filters
            ;;
        BACKSPACE)
            STATE_SEARCH_QUERY="${STATE_SEARCH_QUERY%?}"
            _sm__apply_search_filters
            ;;
        [[:print:]])
            STATE_SEARCH_QUERY+="$key"
            _sm__apply_search_filters
            ;;
    esac
}

# The focus is always on the action bar while help is shown. [search] is skipped there.
_sm__handle_help_key() {
    case "$1" in
        q|Q)
            exit 0
            ;;
        ESC|h|H)
            STATE_HELP_MODE=0
            STATE_FOCUS_AREA="list"
            ;;
        UP)    # _draw__help keeps the offset inside the list
            STATE_HELP_SCROLL_OFFSET=$(( STATE_HELP_SCROLL_OFFSET - 1 ))
            ;;
        DOWN)
            STATE_HELP_SCROLL_OFFSET=$(( STATE_HELP_SCROLL_OFFSET + 1 ))
            ;;
        LEFT)
            if (( STATE_SYS_BTN > BTN_SERVICES )); then
                STATE_SYS_BTN=$(( STATE_SYS_BTN == BTN_CLEAR ? BTN_SCRIPTS : STATE_SYS_BTN - 1 ))
            fi
            ;;
        RIGHT)
            if (( STATE_SYS_BTN < BTN_HELP )); then
                STATE_SYS_BTN=$(( STATE_SYS_BTN == BTN_SCRIPTS ? BTN_CLEAR : STATE_SYS_BTN + 1 ))
            fi
            ;;
        ENTER)
            STATE_HELP_MODE=0
            _sm__execute_enter_action
            ;;
    esac
}

_sm__execute_enter_action() {
    if [[ "$STATE_FOCUS_AREA" == "system" ]]; then
        case "$STATE_SYS_BTN" in
            "$BTN_SERVICES") _sm__switch_view "services" ;;
            "$BTN_SCRIPTS") _sm__switch_view "scripts" ;;
            "$BTN_SEARCH") STATE_SEARCH_MODE=1 ;;
            "$BTN_CLEAR") modals__clear_config_logs ;;
            "$BTN_HELP") _sm__open_help_view ;;
        esac
        return 0
    fi

    if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        if (( ${#STATE_VISIBLE_SCRIPTS[@]} > 0 )); then
            local s_idx="${STATE_VISIBLE_SCRIPTS[$STATE_SCRIPTS_ROW]}"
            scripts__run "${STATE_SCRIPTS_NAMES[$s_idx]}" "${STATE_SCRIPTS_PATHS[$s_idx]}"
        fi
        return 0
    fi

    if (( ${#STATE_VISIBLE_SERVICES[@]} > 0 )); then
        local svc="${STATE_VISIBLE_SERVICES[$STATE_SERVICES_ROW]}"
        local u_state="${STATE_SVC_UNIT[$svc]:-unknown}"

        case "$STATE_SELECTED_BTN" in
            0)
                if data__is_running "$svc"; then
                    modals__execute_service_action "$svc" "stop"
                else
                    modals__execute_service_action "$svc" "start"
                fi
                ;;
            1)
                modals__execute_service_action "$svc" "restart"
                ;;
            2)
                if [[ "$u_state" == "enabled" ]]; then
                    modals__execute_service_action "$svc" "disable"
                else
                    modals__execute_service_action "$svc" "enable"
                fi
                ;;
        esac
    fi
}

_sm__handle_nav_key() {
    # Row and length of the list on screen
    local count=0
    if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        local -n row=STATE_SCRIPTS_ROW
        count=${#STATE_VISIBLE_SCRIPTS[@]}
    else
        local -n row=STATE_SERVICES_ROW
        count=${#STATE_VISIBLE_SERVICES[@]}
    fi

    case "$1" in
        q|Q)
            exit 0
            ;;
        h|H)
            _sm__open_help_view
            ;;
        c|C)
            modals__clear_config_logs
            ;;
        d|D)
            STATE_INFO_MODE=$(( 1 - STATE_INFO_MODE ))
            ;;
        r|R)
            if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
                if scripts__load; then
                    state__set_status "Status: Scripts configuration refreshed."
                fi
            else
                local rc=0
                data__load_services || rc=1
                data__refresh || rc=1
                if (( rc == 0 )); then
                    state__set_status "Status: Systemd cache and process metrics refreshed."
                fi
            fi
            ;;
        j|J)
            if [[ "$STATE_CURRENT_VIEW" == "services" ]] && (( count > 0 )); then
                modals__show_logs "${STATE_VISIBLE_SERVICES[row]}"
            fi
            ;;
        i|I)
            if [[ "$STATE_CURRENT_VIEW" == "services" ]] && (( count > 0 )); then
                modals__show_status "${STATE_VISIBLE_SERVICES[row]}"
            fi
            ;;
        f|F)
            STATE_SEARCH_MODE=1
            STATE_FOCUS_AREA="system"
            ;;
        ESC)
            if [[ -n "$STATE_SEARCH_QUERY" ]]; then
                STATE_SEARCH_QUERY=""
                _sm__apply_search_filters
                state__set_status "Status: Search filter cleared."
            elif (( count > 0 )); then
                STATE_FOCUS_AREA="list"
            fi
            ;;
        TAB)
            if [[ "$STATE_FOCUS_AREA" == "list" ]]; then
                STATE_FOCUS_AREA="system"
            elif (( count > 0 )); then
                STATE_FOCUS_AREA="list"
            fi
            ;;
        HOME)
            if (( count > 0 )); then
                STATE_FOCUS_AREA="list"
                row=0
            fi
            ;;
        END)
            if (( count > 0 )); then
                STATE_FOCUS_AREA="list"
                row=$(( count - 1 ))
            fi
            ;;
        UP)
            if [[ "$STATE_FOCUS_AREA" == "list" ]]; then
                if (( row > 0 )); then
                    row=$(( row - 1 ))
                else
                    _sm__focus_action_bar
                fi
            fi
            ;;
        DOWN)
            if [[ "$STATE_FOCUS_AREA" == "system" ]]; then
                if (( count > 0 )); then
                    STATE_FOCUS_AREA="list"
                fi
            elif (( row < count - 1 )); then
                row=$(( row + 1 ))
            fi
            ;;
        p|P)
            _sm__focus_action_bar
            ;;
        LEFT)
            if [[ "$STATE_FOCUS_AREA" == "system" ]]; then
                if (( STATE_SYS_BTN > BTN_SERVICES )); then
                    STATE_SYS_BTN=$(( STATE_SYS_BTN - 1 ))
                fi
            elif [[ "$STATE_CURRENT_VIEW" == "services" ]] && (( STATE_SELECTED_BTN > 0 )); then
                STATE_SELECTED_BTN=$(( STATE_SELECTED_BTN - 1 ))
            fi
            ;;
        RIGHT)
            if [[ "$STATE_FOCUS_AREA" == "system" ]]; then
                if (( STATE_SYS_BTN < BTN_HELP )); then
                    STATE_SYS_BTN=$(( STATE_SYS_BTN + 1 ))
                fi
            elif [[ "$STATE_CURRENT_VIEW" == "services" ]] && (( STATE_SELECTED_BTN < 2 )); then
                STATE_SELECTED_BTN=$(( STATE_SELECTED_BTN + 1 ))
            fi
            ;;
        ENTER)
            _sm__execute_enter_action
            ;;
        s|S)
            if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
                _sm__switch_view "services"
            else
                _sm__switch_view "scripts"
            fi
            ;;
        a|A)
            if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
                scripts__add_prompt
            elif (( count > 0 )); then
                data__add_to_user_config "${STATE_VISIBLE_SERVICES[row]}"
                data__filter_services
            fi
            ;;
        x|X)
            if (( count == 0 )); then
                return 0
            fi
            if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
                local script_idx="${STATE_VISIBLE_SCRIPTS[row]}"
                scripts__remove_from_config "${STATE_SCRIPTS_NAMES[script_idx]}" "${STATE_SCRIPTS_PATHS[script_idx]}"
            else
                data__remove_from_user_config "${STATE_VISIBLE_SERVICES[row]}"
                data__filter_services
            fi
            ;;
    esac
}

# ==============================================================================
# MAIN ENTRY POINT
# ==============================================================================

main() {
    local cli_rc=0
    cli__parse "$0" "$@" || cli_rc=$?
    if (( cli_rc == 2 )); then
        return 0
    elif (( cli_rc != 0 )); then
        return "$cli_rc"
    fi

    # Pre-flight Terminal Check
    if [[ ! -t 0 || ! -t 1 ]]; then
        printf "Error: Standard input/output is not a terminal.\n" >&2
        return 1
    fi

    _sm__use_utf8

    constants__init_paths \
        "$_CLI_OVERRIDE_CONFIG_FILE" \
        "$_CLI_OVERRIDE_LOG_FILE" \
        "$_CLI_OVERRIDE_SCRIPTS_CONFIG"

    _sm__install_traps

    # A list that cannot be loaded leaves its error in the status bar
    data__load_services || true
    scripts__load || true
    data__refresh || true
    audit__check_log

    # Enter alternate screen buffer and configure raw terminal only after
    # CLI parsing and pre-flight checks pass, right before the TUI loop.
    term__enter_tui_mode

    local key=""

    while true; do
        # Do not allow losing focus from action bar when a list is empty
        if [[ "$STATE_FOCUS_AREA" == "list" ]] && state__is_current_list_empty; then
            _sm__focus_action_bar
        fi

        draw__ui
        input__read_key key || break

        if [[ "$key" == "RESIZE" ]]; then
            term__refresh_size
        elif state__is_term_too_small; then
            # The selected item is not visible, so do not act on it
            [[ "$key" != [qQ] ]] || break
        elif (( STATE_SEARCH_MODE == 1 )); then
            _sm__handle_search_key "$key"
        elif (( STATE_HELP_MODE == 1 )); then
            _sm__handle_help_key "$key"
        else
            _sm__handle_nav_key "$key"
        fi
    done
}

main "$@"
