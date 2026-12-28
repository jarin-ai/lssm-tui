# shellcheck shell=bash
# ==============================================================================
# TUI SCREEN LAYOUT STRUCTURE RENDERING
# ==============================================================================

readonly DRAW_CHEAT_LINES=(
    "  [↑ / ↓]       Navigate rows or switch to system action bar"
    "  [Home / End]  Jump to first / last item in the current list"
    "  [← / →]       Navigate action buttons across highlighted row"
    "  [Tab]         Toggle focus between list and system action bar"
    "  [p / P]       Jump directly to top system action bar"
    "  [Enter]       Execute highlighted action (service action or script)"
    "  [s / S]       Toggle between Services view and User Scripts view"
    "  [a / A]       Add script to config (scripts) / pin service (services)"
    "  [x / X]       Remove script (scripts) / unpin service (services)"
    "  [f / F]       Enter Search Mode (filter by name or description/path)"
    "  [ESC]         Exit active search / clear filter / focus list / close help"
    "  [d / D]       Toggle Information Area (Description <-> CPU/Memory/PID)"
    "  [j / J]       Open journalctl log viewer modal (services view)"
    "  [i / I]       Open systemctl status inspection modal (services view)"
    "  [r / R]       Manually refresh status cache / reload scripts"
    "  [c / C]       Clear config and audit logs (prompts confirmation)"
    "  [h / H]       Open / close keybinding cheat sheet view"
    "  [q / Q]       Cleanly exit service manager"
)

# Populate the context-sensitive hint string via nameref (no subshell).
# Inputs: $1=nameref to output string
# Outputs: sets referenced variable
# Returns: 0
draw__get_hint_text() {
    local -n _dght_out="$1"

    if (( STATE_SEARCH_MODE == 1 )); then
        _dght_out="Type query. Press [Enter] to finish search, [ESC] to cancel filter."
        return 0
    fi

    if (( STATE_HELP_MODE == 1 && STATE_SYS_BTN == BTN_HELP )); then
        _dght_out="Press [ESC] or [h] to close help. [↑ / ↓] scroll."
        return 0
    fi

    if [[ "$STATE_FOCUS_AREA" == "system" ]] || (( STATE_HELP_MODE == 1 )); then
        case "$STATE_SYS_BTN" in
            "$BTN_SERVICES") _dght_out="Press [Enter] to switch to services view." ;;
            "$BTN_SCRIPTS") _dght_out="Press [Enter] to switch to user scripts view (or press 's')." ;;
            "$BTN_SEARCH") _dght_out="Press [Enter] to enter Search Mode (or press 'f')." ;;
            "$BTN_CLEAR") _dght_out="Press [Enter] to clear config & logs (or press 'c')." ;;
            "$BTN_HELP") _dght_out="Press [Enter] to view keybinding cheat sheet (or press 'h')." ;;
            *) _dght_out="" ;;
        esac
        return 0
    fi

    if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        if (( ${#STATE_VISIBLE_SCRIPTS[@]} == 0 )); then
            _dght_out="Press [a] to add a new script. [p] jump to action bar."
            return 0
        fi
        _dght_out="[Enter] run. [a] add. [x] remove. [r] reload. [p] action bar."
        return 0
    fi

    if (( ${#STATE_VISIBLE_SERVICES[@]} == 0 )); then
        _dght_out="[r] refresh. [ESC] clear search filter. [p] action bar."
        return 0
    fi

    local _dght_svc="${STATE_VISIBLE_SERVICES[$STATE_SERVICES_ROW]}"
    if data__is_pinned "$_dght_svc"; then
        _dght_out="[x] unpin service. [j] logs. [i] status. [d] info. [r] refresh."
    else
        _dght_out="[a] pin service. [j] logs. [i] status. [d] info. [r] refresh."
    fi
}

_draw__help() {
    local available_rows="$1"
    local i=0

    ui__print_box_line "  KEYBINDING    ACTION / DESCRIPTION" "$COLOR_SECONDARY$COLOR_BOLD"

    # Selecting the first visible row only keeps the offset inside the list
    util__scroll_to STATE_HELP_SCROLL_OFFSET "$STATE_HELP_SCROLL_OFFSET" "${#DRAW_CHEAT_LINES[@]}" "$available_rows"

    for (( i=0; i < available_rows; i++ )); do
        ui__print_box_line "${DRAW_CHEAT_LINES[STATE_HELP_SCROLL_OFFSET + i]:-}" "$COLOR_SECONDARY"
    done
}

_draw__services_list() {
    local available_rows="$1"
    local rendered=0

    ui__print_box_line "  SERVICE          STATE        ACTION 1  RESTART     STARTUP     ACTION 2" "$COLOR_SECONDARY$COLOR_BOLD"

    local total_visible=${#STATE_VISIBLE_SERVICES[@]}
    if (( total_visible == 0 )); then
        if [[ -n "$STATE_SEARCH_QUERY" ]]; then
            ui__print_box_line "  (No services match search filter)" "$COLOR_MUTED"
        else
            ui__print_box_line "  (No services found)" "$COLOR_MUTED"
        fi
        rendered=1
    fi

    local has_separator=0
    if (( STATE_PINNED_COUNT > 0 && total_visible > STATE_PINNED_COUNT )); then
        has_separator=1
    fi

    local selected_vrow=$STATE_SERVICES_ROW
    if (( has_separator == 1 && STATE_SERVICES_ROW >= STATE_PINNED_COUNT )); then
        selected_vrow=$(( selected_vrow + 1 ))
    fi

    local total_vrows=$(( total_visible + has_separator ))
    util__scroll_to STATE_SERVICES_SCROLL_OFFSET "$selected_vrow" "$total_vrows" "$available_rows"

    local vrow=0 service_idx=0 svc="" a_state="" u_state=""
    local btn1_label="" btn3_label="" pad_svc="" row=""
    local col_svc="" is_row_active=0 col_act="" col_unt=""
    local -a btn_styles=()

    for (( ; rendered < available_rows; rendered++ )); do
        vrow=$(( STATE_SERVICES_SCROLL_OFFSET + rendered ))
        if (( vrow >= total_vrows )); then
            ui__print_box_line ""
            continue
        fi

        if (( has_separator == 1 && vrow == STATE_PINNED_COUNT )); then
            ui__print_box_line "            ── pinned ──────────────────────────── systemctl ──" "$COLOR_MUTED"
            continue
        fi

        service_idx=$vrow
        if (( has_separator == 1 && vrow > STATE_PINNED_COUNT )); then
            service_idx=$(( service_idx - 1 ))
        fi

        svc="${STATE_VISIBLE_SERVICES[$service_idx]}"
        a_state="${STATE_SVC_ACTIVE[$svc]:-unknown}"
        u_state="${STATE_SVC_UNIT[$svc]:-unknown}"

        btn1_label="[start]"
        if data__is_running "$svc"; then
            btn1_label="[stop]"
        fi
        btn3_label="[enable]"
        if [[ "$u_state" == "enabled" ]]; then
            btn3_label="[disable]"
        fi

        col_svc="$COLOR_TEXT"
        is_row_active=0
        if [[ "$STATE_FOCUS_AREA" == "list" ]] && (( service_idx == STATE_SERVICES_ROW )); then
            is_row_active=1
            col_svc="${COLOR_BOLD}${COLOR_TEXT}"
        fi

        if data__is_pinned "$svc"; then
            if (( is_row_active == 1 )); then
                col_svc="${COLOR_BOLD}${COLOR_ACCENT}"
            else
                col_svc="${COLOR_ACCENT}"
            fi
        fi

        col_act="$COLOR_MUTED"
        case "$a_state" in
            active)
                col_act="$COLOR_SUCCESS"
                ;;
            failed)
                col_act="${COLOR_ERROR}${COLOR_BOLD}"
                ;;
            activating|reloading|deactivating)
                col_act="$COLOR_WARN"
                ;;
        esac

        col_unt="$COLOR_MUTED"
        case "$u_state" in
            enabled)
                col_unt="$COLOR_SUCCESS"
                ;;
            masked|not-found)
                col_unt="$COLOR_ERROR"
                ;;
            static|indirect)
                col_unt="$COLOR_WARN"
                ;;
        esac

        btn_styles=("$COLOR_PRIMARY" "$COLOR_PRIMARY" "$COLOR_PRIMARY")
        if (( is_row_active == 1 )); then
            btn_styles[STATE_SELECTED_BTN]="$COLOR_HIGHLIGHT"
        fi

        # Pad the plain text only. printf would count color codes as characters.
        util__pad pad_svc "$svc" 16
        printf -v row '  %s%s%s %s%-12.12s%s %s%-9.9s%s %s%-11.11s%s %s%-11.11s%s %s%-9.9s%s ' \
            "$col_svc" "$pad_svc" "$COLOR_RESET" \
            "$col_act" "$a_state" "$COLOR_RESET" \
            "${btn_styles[0]}" "$btn1_label" "$COLOR_RESET" \
            "${btn_styles[1]}" "[restart]" "$COLOR_RESET" \
            "$col_unt" "$u_state" "$COLOR_RESET" \
            "${btn_styles[2]}" "$btn3_label" "$COLOR_RESET"
        ui__print_box_row "$row"
    done
}

_draw__scripts_list() {
    local available_rows="$1"
    local rendered=0

    ui__print_box_line "  SCRIPT                 PATH                                     ACTION" "$COLOR_SECONDARY$COLOR_BOLD"

    local total_visible=${#STATE_VISIBLE_SCRIPTS[@]}
    if (( total_visible == 0 )); then
        ui__print_box_line "  No scripts to be displayed." "$COLOR_MUTED"
        rendered=1
    fi

    util__scroll_to STATE_SCRIPTS_SCROLL_OFFSET "$STATE_SCRIPTS_ROW" "$total_visible" "$available_rows"

    local row_idx=0 script_idx=0 pad_name="" pad_path=""
    local col_name="" col_path="" col_btn=""

    for (( ; rendered < available_rows; rendered++ )); do
        row_idx=$(( STATE_SCRIPTS_SCROLL_OFFSET + rendered ))
        if (( row_idx >= total_visible )); then
            ui__print_box_line ""
            continue
        fi

        script_idx="${STATE_VISIBLE_SCRIPTS[row_idx]}"
        util__pad pad_name "${STATE_SCRIPTS_NAMES[script_idx]}" 22
        util__pad pad_path "${STATE_SCRIPTS_PATHS[script_idx]}" 40

        col_name="$COLOR_TEXT"
        col_path="$COLOR_MUTED"
        col_btn="$COLOR_PRIMARY"
        if [[ "$STATE_FOCUS_AREA" == "list" ]] && (( row_idx == STATE_SCRIPTS_ROW )); then
            col_name="${COLOR_BOLD}${COLOR_TEXT}"
            col_path="${COLOR_TEXT}"
            col_btn="$COLOR_HIGHLIGHT"
        fi

        ui__print_box_row "  ${col_name}${pad_name}${COLOR_RESET} ${col_path}${pad_path}${COLOR_RESET} ${col_btn}[run]    ${COLOR_RESET} "
    done
}

_draw__action_bar() {
    local pad=""
    if (( STATE_SEARCH_MODE == 1 )); then
        local max_query_len=$(( INNER_WIDTH - 11 ))    # 11 = "  Search: " and the cursor
        local shown_query="$STATE_SEARCH_QUERY"
        if (( ${#shown_query} > max_query_len )); then
            shown_query="${shown_query: -$max_query_len}"
        fi
        printf -v pad '%*s' "$(( max_query_len - ${#shown_query} ))" ""
        ui__print_box_row "  ${COLOR_ACCENT}Search: ${COLOR_RESET}${COLOR_BOLD}${COLOR_TEXT}${shown_query}${COLOR_PRIMARY}_${COLOR_RESET}${pad}"
    else
        local -a labels=("[services]" "[scripts]" "[search]" "[clear]" "[help]")    # Order of BTN_*
        local -a styles=()
        local i=0 plain="  Actions:" colored="  Actions:"

        if [[ "$STATE_FOCUS_AREA" == "system" ]]; then
            styles=("$COLOR_PRIMARY" "$COLOR_PRIMARY" "$COLOR_PRIMARY" "$COLOR_PRIMARY" "$COLOR_PRIMARY")
            styles[STATE_SYS_BTN]="$COLOR_HIGHLIGHT"
        else
            styles=("$COLOR_ACCENT" "$COLOR_ACCENT" "$COLOR_ACCENT" "$COLOR_ACCENT" "$COLOR_ACCENT")
            if [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
                styles[BTN_SCRIPTS]="${COLOR_BOLD}${COLOR_TEXT}"
            else
                styles[BTN_SERVICES]="${COLOR_BOLD}${COLOR_TEXT}"
            fi
        fi

        for i in "${!labels[@]}"; do
            plain+="  ${labels[i]}"
            colored+="  ${styles[i]}${labels[i]}${COLOR_RESET}"
        done
        printf -v pad '%*s' "$(( INNER_WIDTH - ${#plain} ))" ""
        ui__print_box_row "${colored}${pad}"
    fi
}

_draw__info_area() {
    local available_rows="$1"
    local info_text=""
    if (( STATE_HELP_MODE == 1 )); then
        local cur_from=$(( STATE_HELP_SCROLL_OFFSET + 1 ))
        local cur_to=$(( STATE_HELP_SCROLL_OFFSET + available_rows ))
        if (( cur_to > ${#DRAW_CHEAT_LINES[@]} )); then
            cur_to=${#DRAW_CHEAT_LINES[@]}
        fi
        info_text="  Information: Keybinding Cheat Sheet (Lines ${cur_from}-${cur_to} of ${#DRAW_CHEAT_LINES[@]})"
    elif [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        if (( ${#STATE_VISIBLE_SCRIPTS[@]} > 0 )); then
            local actual_idx="${STATE_VISIBLE_SCRIPTS[$STATE_SCRIPTS_ROW]}"
            local s_name="${STATE_SCRIPTS_NAMES[$actual_idx]}"
            local s_path="${STATE_SCRIPTS_PATHS[$actual_idx]}"
            info_text="  Script: ${s_name} | Path: ${s_path}"
        else
            info_text="  Information: No script selected (press [a] to add script)"
        fi
    else
        if (( ${#STATE_VISIBLE_SERVICES[@]} > 0 )); then
            # The list cuts names to 16 characters, so this line shows the full name.
            local cur_svc="${STATE_VISIBLE_SERVICES[$STATE_SERVICES_ROW]}"
            if (( STATE_INFO_MODE == 0 )); then
                info_text="  ${cur_svc}: ${STATE_SVC_DESC[$cur_svc]:-No description available}"
            else
                local cpu_val="${STATE_CPU_USAGE[$cur_svc]:-0.0}"
                local mem_val="${STATE_MEM_USAGE[$cur_svc]:-0.0}"
                local pid_val="${STATE_SVC_PID[$cur_svc]:-0}"
                if [[ "$pid_val" == "0" ]]; then
                    pid_val="None"
                fi
                info_text="  ${cur_svc} | CPU: ${cpu_val}% | Mem: ${mem_val} MB | PID: ${pid_val}"
            fi
        else
            info_text="  Information: No service selected"
        fi
    fi
    ui__print_box_line "$info_text" "$COLOR_ACCENT"
}

# Render the full TUI screen frame to stdout.
# Inputs: none (reads STATE_* globals)
# Outputs: formatted TUI frame on stdout
# Returns: 0
draw__ui() {
    if state__is_term_too_small; then
        printf '%s%sWindow too small: %sx%s, need %sx%s. [q] quit' "$TERM_CURSOR_HOME" "$TERM_CLEAR_SCREEN" \
            "$STATE_TERM_COLS" "$STATE_TERM_LINES" "$MIN_TERM_COLS" "$MIN_TERM_LINES"
        return 0
    fi

    # Clear only when needed, to eliminate screen flicker
    if (( STATE_SCREEN_DIRTY == 1 )); then
        printf '%s' "$TERM_CLEAR_SCREEN"
        STATE_SCREEN_DIRTY=0
    fi
    printf '%s' "$TERM_CURSOR_HOME"

    # 1. Application Title Banner
    ui__print_box_top
    local title_str="Linux systemctl manager"
    if [[ -n "$STATE_SEARCH_QUERY" ]] && (( STATE_SEARCH_MODE == 0 )); then
        title_str+=" - filter: ${STATE_SEARCH_QUERY}"
        title_str="${title_str:0:$INNER_WIDTH}"
    fi
    local pad=""
    printf -v pad '%*s' "$(( (INNER_WIDTH - ${#title_str}) / 2 ))" ""
    ui__print_box_line "${pad}${title_str}" "$COLOR_TITLE$COLOR_BOLD"

    ui__print_box_divider

    # 2. System Action Bar
    _draw__action_bar

    ui__print_box_divider

    # 3. Main List Area
    local available_rows=0
    util__clamp_list_rows "$STATE_TERM_LINES" available_rows

    if (( STATE_HELP_MODE == 1 )); then
        _draw__help "$available_rows"
    elif [[ "$STATE_CURRENT_VIEW" == "scripts" ]]; then
        _draw__scripts_list "$available_rows"
    else
        _draw__services_list "$available_rows"
    fi

    ui__print_box_divider

    # 4. Information Area
    _draw__info_area "$available_rows"

    ui__print_box_divider

    # 5. Hint Area
    local hint_body=""
    draw__get_hint_text hint_body
    ui__print_box_line "  Hint: ${hint_body}" "$COLOR_MUTED"

    ui__print_box_divider

    # 6. Status Bar
    local col_status="$COLOR_PRIMARY"
    case "$STATE_STATUS_LEVEL" in
        ok) col_status="$COLOR_SUCCESS" ;;
        error) col_status="${COLOR_ERROR}${COLOR_BOLD}" ;;
    esac
    ui__print_box_line "  ${STATE_CURRENT_STATUS}" "$col_status"

    ui__print_box_bottom
}
