# shellcheck shell=bash
# ==============================================================================
# USER SCRIPTS MANAGER & RUNNER
# Scripts are stored as name=path in SCRIPTS_CONFIG_FILE.
# ==============================================================================

_SCRIPTS_CONFIG_COMMENTS=()    # Also holds lines that are no script entry, so that saving keeps them

# Load script entries from SCRIPTS_CONFIG_FILE and apply current search filter.
# Inputs: none (reads SCRIPTS_CONFIG_FILE)
# Outputs: populates STATE_SCRIPTS_NAMES, STATE_SCRIPTS_PATHS, STATE_VISIBLE_SCRIPTS
# Returns: 0, or 1 with an error status if the file cannot be read
scripts__load() {
    # Indices change when the file changed, so remember the selected script itself
    local selected_idx="${STATE_VISIBLE_SCRIPTS[STATE_SCRIPTS_ROW]:-}" selected=""
    if [[ -n "$selected_idx" ]]; then
        selected="${STATE_SCRIPTS_NAMES[selected_idx]:-}=${STATE_SCRIPTS_PATHS[selected_idx]:-}"
        selected_idx=""
    fi

    STATE_SCRIPTS_NAMES=()
    STATE_SCRIPTS_PATHS=()
    _SCRIPTS_CONFIG_COMMENTS=()

    if [[ ! -f "$SCRIPTS_CONFIG_FILE" ]]; then
        scripts__filter
        return 0
    fi
    if [[ ! -r "$SCRIPTS_CONFIG_FILE" ]]; then
        scripts__filter
        state__set_status "Status: Error: Cannot read ${SCRIPTS_CONFIG_FILE}" error
        return 1
    fi

    local line="" name="" path=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        util__trim line
        [[ "$line" == \#* ]] && _SCRIPTS_CONFIG_COMMENTS+=("$line")
        [[ -z "$line" || "$line" == \#* ]] && continue

        # A name can contain ":", and a path can contain "="
        if [[ "$line" == *"="* && ! "$line" =~ ^[^=:]*:[[:space:]]*[/~] ]]; then
            name="${line%%=*}"
            path="${line#*=}"
        elif [[ "$line" == *":"* ]]; then
            name="${line%%:*}"
            path="${line#*:}"
        else
            _SCRIPTS_CONFIG_COMMENTS+=("$line")
            continue
        fi

        util__trim name
        util__trim path
        if [[ -z "$name" || -z "$path" ]]; then
            _SCRIPTS_CONFIG_COMMENTS+=("$line")
            continue
        fi

        if [[ -z "$selected_idx" && "${name}=${path}" == "$selected" ]]; then
            selected_idx=${#STATE_SCRIPTS_NAMES[@]}
        fi
        STATE_SCRIPTS_NAMES+=("$name")
        STATE_SCRIPTS_PATHS+=("$path")
    done < "$SCRIPTS_CONFIG_FILE"

    scripts__filter "$selected_idx"
}

# Filter STATE_SCRIPTS_NAMES/PATHS by STATE_SEARCH_QUERY into STATE_VISIBLE_SCRIPTS.
# Inputs: $1=index of the selected script (optional, defaults to the one under the cursor)
#         Reads STATE_SEARCH_QUERY, STATE_SCRIPTS_NAMES, STATE_SCRIPTS_PATHS
# Outputs: updates STATE_VISIBLE_SCRIPTS and STATE_SCRIPTS_ROW
# Returns: 0
scripts__filter() {
    local selected="${1-${STATE_VISIBLE_SCRIPTS[STATE_SCRIPTS_ROW]:-}}"
    STATE_VISIBLE_SCRIPTS=()

    local i=0
    for i in "${!STATE_SCRIPTS_NAMES[@]}"; do
        state__matches_search "${STATE_SCRIPTS_NAMES[i]}" "${STATE_SCRIPTS_PATHS[i]}" || continue
        STATE_VISIBLE_SCRIPTS+=("$i")
    done

    util__keep_selection STATE_SCRIPTS_ROW STATE_VISIBLE_SCRIPTS "$selected"
}

# Persist STATE_SCRIPTS_NAMES and STATE_SCRIPTS_PATHS to SCRIPTS_CONFIG_FILE, with the comments of the loaded file on top.
# Inputs: none
# Outputs: writes SCRIPTS_CONFIG_FILE; if that fails, reloads the saved scripts and sets an error status
# Returns: 0 if saved, 1 otherwise
_scripts__save() {
    local -a lines=("${_SCRIPTS_CONFIG_COMMENTS[@]+"${_SCRIPTS_CONFIG_COMMENTS[@]}"}")
    local i=0
    for i in "${!STATE_SCRIPTS_NAMES[@]}"; do
        lines+=("${STATE_SCRIPTS_NAMES[i]}=${STATE_SCRIPTS_PATHS[i]}")
    done
    util__write_lines "$SCRIPTS_CONFIG_FILE" "${lines[@]+"${lines[@]}"}" || {
        scripts__load || true
        state__set_status "Status: Error: Cannot write ${SCRIPTS_CONFIG_FILE}" error
        return 1
    }
    util__give_to_user "$SCRIPTS_CONFIG_FILE"
}

# Add or update a user script entry in config.
# Inputs: $1=script name, $2=script path
# Outputs: updates script arrays, SCRIPTS_CONFIG_FILE, status, audit log
# Returns: 0
scripts__add_to_config() {
    local name="$1"
    local path="$2"

    # The file format is name=path, so these names would not load back.
    if [[ "$name" == *=* || "$name" == \#* || "$name" =~ :[[:space:]]*[/~] ]]; then
        state__set_status "Status: Error: A script name must not contain '=' or ':/' or start with '#'" error
        return 0
    fi

    scripts__load || return 0    # Keep edits made to the file since the last load
    local i=0 found=0 total=${#STATE_SCRIPTS_NAMES[@]}
    for (( i=0; i < total; i++ )); do
        if [[ "${STATE_SCRIPTS_NAMES[i]}" == "$name" ]]; then
            STATE_SCRIPTS_PATHS[i]="$path"
            found=1
            break
        fi
    done

    if (( found == 0 )); then
        STATE_SCRIPTS_NAMES+=("$name")
        STATE_SCRIPTS_PATHS+=("$path")
    fi

    _scripts__save || return 0
    scripts__filter

    if (( found == 1 )); then
        state__set_status "Status: Updated script '${name}' in config." ok
        audit__log "UPDATE_SCRIPT_CONFIG" "$name" "SUCCESS" "Updated path to ${path}"
    else
        state__set_status "Status: Added script '${name}' to config." ok
        audit__log "ADD_SCRIPT_CONFIG" "$name" "SUCCESS" "Added with path ${path}"
    fi
}

# Remove a user script entry from config. A file edited by hand can hold the same name twice.
# Inputs: $1=script name, $2=script path
# Outputs: updates script arrays, SCRIPTS_CONFIG_FILE, status, audit log
# Returns: 0
scripts__remove_from_config() {
    local target="$1"
    local target_path="$2"
    scripts__load || return 0    # Keep edits made to the file since the last load
    local -a new_names=()
    local -a new_paths=()
    local i=0 found=0 total=${#STATE_SCRIPTS_NAMES[@]}

    for (( i=0; i < total; i++ )); do
        if [[ "${STATE_SCRIPTS_NAMES[i]}" == "$target" && "${STATE_SCRIPTS_PATHS[i]}" == "$target_path" ]]; then
            found=1
        else
            new_names+=("${STATE_SCRIPTS_NAMES[i]}")
            new_paths+=("${STATE_SCRIPTS_PATHS[i]}")
        fi
    done

    if (( found == 0 )); then
        state__set_status "Status: Script '${target}' not found in config."
        return 0
    fi

    STATE_SCRIPTS_NAMES=("${new_names[@]+"${new_names[@]}"}")
    STATE_SCRIPTS_PATHS=("${new_paths[@]+"${new_paths[@]}"}")
    _scripts__save || return 0
    scripts__filter

    state__set_status "Status: Removed script '${target}' from config." ok
    audit__log "REMOVE_SCRIPT_CONFIG" "$target" "SUCCESS" "Removed from config"
}

# Replace a leading "~" or "~/" with the home folder. "~name" is left alone.
# Inputs: $1=nameref to path
# Outputs: modifies referenced variable in place
# Returns: 0
_scripts__expand_home() {
    local -n _seh_path="$1"
    if [[ "$_seh_path" == \~ || "$_seh_path" == \~/* ]]; then
        _seh_path="${REAL_HOME}${_seh_path:1}"
    fi
}

_scripts__prompt_add_modal() {
    local -n _spam_name="$1"
    local -n _spam_path="$2"

    _spam_name=""
    _spam_path=""

    ui__print_box_top
    ui__print_box_line "  ADD USER SCRIPT" "$COLOR_TITLE$COLOR_BOLD"
    ui__print_box_divider
    ui__print_box_line "  Enter script name and path to the .sh file." "$COLOR_TEXT"
    ui__print_box_line "  Config file: ${SCRIPTS_CONFIG_FILE}" "$COLOR_MUTED"
    ui__print_box_line "  Press [Enter] on empty input to cancel." "$COLOR_MUTED"
    ui__print_box_bottom

    # read -e draws the line again when the cursor moves, so it must know the prompt.
    # \001 and \002 mark the colors as text without width.
    local color=$'\001'"$COLOR_PRIMARY$COLOR_BOLD"$'\002' reset=$'\001'"$COLOR_RESET"$'\002'

    printf '\n'
    local _spam_in_name=""
    ui__read_line _spam_in_name -e -p "${color}  Script Name: ${reset}" || return 1
    util__trim _spam_in_name
    if [[ -z "$_spam_in_name" ]]; then
        return 1
    fi

    local _spam_in_path=""
    ui__read_line _spam_in_path -e -p "${color}  Path to .sh file: ${reset}" || return 1
    util__trim _spam_in_path
    if [[ -z "$_spam_in_path" ]]; then
        return 1
    fi

    _scripts__expand_home _spam_in_path
    local _spam_resolved=""
    # -s: keep symlinks, so that "current/deploy.sh" follows later updates
    if _spam_resolved=$(realpath -ms "$_spam_in_path" 2>/dev/null); then
        _spam_in_path="$_spam_resolved"
    fi

    _spam_name="$_spam_in_name"
    _spam_path="$_spam_in_path"
    return 0
}

# Prompt user to add a new script via cooked-terminal modal.
# Inputs: none
# Outputs: adds script on confirmation or sets cancelled status
# Returns: 0
scripts__add_prompt() {
    local new_name=""
    local new_path=""

    if term__with_cooked_terminal _scripts__prompt_add_modal new_name new_path; then
        scripts__add_to_config "$new_name" "$new_path"
    else
        state__set_status "Status: Add script cancelled."
    fi
}

_scripts__run_inner() {
    local script_name="$1"
    local script_path="$2"

    ui__print_box_top
    ui__print_box_line "  Running: ${script_name}" "$COLOR_TITLE$COLOR_BOLD"
    ui__print_box_line "  Path: ${script_path}" "$COLOR_MUTED"
    ui__print_box_divider

    printf '\n'
    if [[ -f "$script_path" ]]; then
        local rc=0
        bash "$script_path" || rc=$?
        printf '\n'
        if (( rc == 0 )); then
            ui__print_box_line "  Script finished (exit 0)." "$COLOR_SUCCESS"
        else
            ui__print_box_line "  Script exited with code ${rc}." "$COLOR_WARN"
        fi
        local result="FAILURE"
        if (( rc == 0 )); then
            result="SUCCESS"
        fi
        audit__log "SCRIPT_RUN" "$script_name" "$result" "exit code ${rc}"
    else
        ui__print_box_line "  Error: Script file not found: ${script_path}" "$COLOR_ERROR$COLOR_BOLD"
        audit__log "SCRIPT_RUN" "$script_name" "FAILURE" "file not found"
    fi

    ui__wait_modal_footer
}

# Execute a registered user script inside a cooked terminal modal.
# Inputs: $1=script name, $2=script path
# Outputs: script execution UI on stdout and audit log entry
# Returns: 0
scripts__run() {
    local script_name="$1"
    local script_path="$2"
    _scripts__expand_home script_path
    term__with_cooked_terminal _scripts__run_inner "$script_name" "$script_path"
}
