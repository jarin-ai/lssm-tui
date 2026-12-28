# shellcheck shell=bash
# ==============================================================================
# DATA LOADING, FILTERING & REFRESH
# ==============================================================================

declare -A _DATA_PINNED_MAP=()
_DATA_CONFIG_COMMENTS=()    # Also holds lines that are no service name, so that saving keeps them
_DATA_INVALID_LINE=""       # First line of CONFIG_FILE that is no service name

# Return 0 if systemctl accepts the name. It stops at the first name it refuses, and the
# services after that one would show no state. Patterns such as "php*" are refused too.
# Inputs: $1=service name without .service
# Outputs: none
# Returns: 0 if valid, 1 otherwise
_data__is_valid_name() {
    local LC_ALL=C    # Plain ASCII ranges, length in bytes
    # The part after "@" must not be missing: "getty@" is a template. A number alone is a job id.
    [[ "$1" =~ ^[A-Za-z0-9:_.\\][A-Za-z0-9:_.\\-]*(@[A-Za-z0-9:_@\\-][A-Za-z0-9:_.@\\-]*)?$ ]] \
        && [[ "$1" == *[!0-9]* ]] && (( ${#1} < 248 ))    # systemd allows 255 with ".service"
}

# Populate STATE_SYSTEMCTL_SERVICES from systemctl list-unit-files.
# Inputs: none
# Outputs: populates STATE_SYSTEMCTL_SERVICES
# Returns: 0, or 1 with an error status if systemctl failed
_data__load_systemctl_services() {
    STATE_SYSTEMCTL_SERVICES=()
    local units="" line="" unit_name="" reason=""

    if ! units=$(systemctl list-unit-files --type=service --state=enabled,disabled --no-legend --no-pager 2>&1); then
        util__first_error reason "$units"
        state__set_status "Status: Error: Cannot list services: ${reason}" error
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        unit_name="${line%% *}"
        [[ "$unit_name" == ?*.service && "$unit_name" != *@* ]] || continue
        unit_name="${unit_name%.service}"
        _data__is_valid_name "$unit_name" || continue
        STATE_SYSTEMCTL_SERVICES+=("$unit_name")
    done <<< "$units"
}

# Sort STATE_USER_SERVICES in place in alphabetic order (case-insensitive with exact tie-break).
# Inputs: none (reads/modifies STATE_USER_SERVICES)
# Outputs: sorts STATE_USER_SERVICES in place
# Returns: 0
_data__sort_user_services() {
    if (( ${#STATE_USER_SERVICES[@]} > 1 )); then
        mapfile -t STATE_USER_SERVICES < <(printf '%s\n' "${STATE_USER_SERVICES[@]}" | sort -f)
    fi
}

# Populate STATE_USER_SERVICES from CONFIG_FILE in sorted alphabetic order.
# Inputs: none (reads CONFIG_FILE)
# Outputs: populates STATE_USER_SERVICES, _DATA_PINNED_MAP, _DATA_CONFIG_COMMENTS and _DATA_INVALID_LINE
# Returns: 0, or 1 with an error status if the file cannot be read
_data__load_user_services() {
    STATE_USER_SERVICES=()
    _DATA_PINNED_MAP=()
    _DATA_CONFIG_COMMENTS=()
    _DATA_INVALID_LINE=""
    if [[ ! -f "$CONFIG_FILE" ]]; then
        return 0
    fi
    if [[ ! -r "$CONFIG_FILE" ]]; then
        state__set_status "Status: Error: Cannot read ${CONFIG_FILE}" error
        return 1
    fi

    local line="" svc=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        util__trim line
        [[ "$line" == \#* ]] && _DATA_CONFIG_COMMENTS+=("$line")
        [[ -z "$line" || "$line" == \#* ]] && continue
        svc="${line%.service}"
        if ! _data__is_valid_name "$svc"; then
            _DATA_CONFIG_COMMENTS+=("$line")
            _DATA_INVALID_LINE="${_DATA_INVALID_LINE:-$line}"
            continue
        fi
        if [[ -z "${_DATA_PINNED_MAP[$svc]+set}" ]]; then
            _DATA_PINNED_MAP["$svc"]=1
            STATE_USER_SERVICES+=("$svc")
        fi
    done < "$CONFIG_FILE"

    _data__sort_user_services
}

# Load both systemd unit list and user pinned services config.
# Inputs: none
# Outputs: updates STATE_SYSTEMCTL_SERVICES and STATE_USER_SERVICES
# Returns: 0, or 1 with an error status if a list could not be loaded or has an invalid name
data__load_services() {
    local rc=0
    _data__load_systemctl_services || rc=1
    _data__load_user_services || rc=1
    if [[ -n "$_DATA_INVALID_LINE" ]] && (( rc == 0 )); then
        state__set_status "Status: Error: Not a service name in ${CONFIG_FILE##*/}: ${_DATA_INVALID_LINE}" error
        rc=1
    fi
    return "$rc"
}

# Load the pinned services again, to keep edits made to the file since the last load.
# Inputs: none
# Outputs: like _data__load_user_services; also reads the state of services that are new in the file
# Returns: 0, or 1 with an error status if the file cannot be read
_data__reload_user_services() {
    _data__load_user_services || return 1
    local s=""
    for s in "${STATE_USER_SERVICES[@]+"${STATE_USER_SERVICES[@]}"}"; do
        if [[ -z "${STATE_SVC_ACTIVE[$s]+set}" ]]; then
            data__refresh || true
            return 0
        fi
    done
}

# Persist STATE_USER_SERVICES to CONFIG_FILE, with the comments of the loaded file on top.
# Inputs: none (reads CONFIG_FILE, STATE_USER_SERVICES)
# Outputs: writes CONFIG_FILE; if that fails, reloads the saved pins and sets an error status
# Returns: 0 if saved, 1 otherwise
_data__save_user_config() {
    util__write_lines "$CONFIG_FILE" "${_DATA_CONFIG_COMMENTS[@]+"${_DATA_CONFIG_COMMENTS[@]}"}" \
        "${STATE_USER_SERVICES[@]+"${STATE_USER_SERVICES[@]}"}" || {
        _data__load_user_services || true
        state__set_status "Status: Error: Cannot write ${CONFIG_FILE}" error
        return 1
    }
    util__give_to_user "$CONFIG_FILE"
}

# Return 0 if the given service is pinned, 1 otherwise.
# Inputs: $1=service name
# Outputs: none
# Returns: 0 if pinned, 1 otherwise
data__is_pinned() {
    [[ -n "${_DATA_PINNED_MAP[$1]+set}" ]]
}

# Return 0 if the given service can be stopped, 1 otherwise. A crashed service that waits
# for its automatic restart is "activating".
# Inputs: $1=service name
# Outputs: none
# Returns: 0 if it can be stopped, 1 otherwise
data__is_running() {
    [[ "${STATE_SVC_ACTIVE[$1]:-unknown}" =~ ^(active|activating|reloading)$ ]]
}

# Get the action behind a button of a service. The label and [Enter] both use it.
# Inputs: $1=nameref to output string, $2=service name, $3=button: 0, 1 or 2 (see STATE_SELECTED_BTN)
# Outputs: sets referenced variable to start, stop, restart, enable or disable
# Returns: 0
data__get_action() {
    local -n _dga_out="$1"
    case "$3" in
        0)
            _dga_out="start"
            if data__is_running "$2"; then
                _dga_out="stop"
            fi
            ;;
        1)
            _dga_out="restart"
            ;;
        2)
            _dga_out="enable"
            if [[ "${STATE_SVC_UNIT[$2]:-unknown}" == "enabled" ]]; then
                _dga_out="disable"
            fi
            ;;
    esac
}

# Pin a service to the top of the services list and save config.
# Inputs: $1=service name
# Outputs: updates STATE_USER_SERVICES, _DATA_PINNED_MAP, CONFIG_FILE, status, audit log
# Returns: 0
data__add_to_user_config() {
    local svc="$1"
    _data__reload_user_services || return 0
    if data__is_pinned "$svc"; then
        state__set_status "Status: '${svc}' is already pinned."
        return 0
    fi

    STATE_USER_SERVICES+=("$svc")
    _data__sort_user_services
    _DATA_PINNED_MAP["$svc"]=1
    _data__save_user_config || return 0
    audit__log "ADD_CONFIG" "$svc" "SUCCESS" "Pinned '${svc}'"
    state__set_status "Status: '${svc}' pinned to top." ok
}

# Unpin a service from user config.
# Inputs: $1=service name
# Outputs: updates STATE_USER_SERVICES, _DATA_PINNED_MAP, CONFIG_FILE, status, audit log
# Returns: 0
data__remove_from_user_config() {
    local svc="$1"
    _data__reload_user_services || return 0
    if ! data__is_pinned "$svc"; then
        state__set_status "Status: '${svc}' is not pinned."
        return 0
    fi

    local -a new_list=()
    local existing=""
    for existing in "${STATE_USER_SERVICES[@]+"${STATE_USER_SERVICES[@]}"}"; do
        if [[ "$existing" != "$svc" ]]; then
            new_list+=("$existing")
        fi
    done

    STATE_USER_SERVICES=("${new_list[@]+"${new_list[@]}"}")
    unset '_DATA_PINNED_MAP[$svc]'
    _data__save_user_config || return 0
    audit__log "REMOVE_CONFIG" "$svc" "SUCCESS" "Unpinned '${svc}'"
    state__set_status "Status: '${svc}' unpinned." ok
}

# Build STATE_VISIBLE_SERVICES: matching pinned services first, then unpinned system services.
# The cursor stays on the same service when its row changes (pin, unpin, search, reload).
# Inputs: none (reads STATE_SEARCH_QUERY, STATE_USER_SERVICES, STATE_SYSTEMCTL_SERVICES, STATE_SVC_DESC)
# Outputs: updates STATE_VISIBLE_SERVICES, STATE_PINNED_COUNT, STATE_SERVICES_ROW
# Returns: 0
data__filter_services() {
    local selected="${STATE_VISIBLE_SERVICES[STATE_SERVICES_ROW]:-}"

    # shellcheck disable=SC2034
    STATE_VISIBLE_SERVICES=()
    STATE_PINNED_COUNT=0

    local s=""

    # --- Pinned section ---
    for s in "${STATE_USER_SERVICES[@]+"${STATE_USER_SERVICES[@]}"}"; do
        state__matches_search "$s" "${STATE_SVC_DESC[$s]:-}" || continue
        STATE_VISIBLE_SERVICES+=("$s")
        STATE_PINNED_COUNT=$(( STATE_PINNED_COUNT + 1 ))
    done

    # --- System section (exclude pinned) ---
    for s in "${STATE_SYSTEMCTL_SERVICES[@]+"${STATE_SYSTEMCTL_SERVICES[@]}"}"; do
        data__is_pinned "$s" && continue
        state__matches_search "$s" "${STATE_SVC_DESC[$s]:-}" || continue
        STATE_VISIBLE_SERVICES+=("$s")
    done

    util__keep_selection STATE_SERVICES_ROW STATE_VISIBLE_SERVICES "$selected"
}

# Format KiB as MB with one decimal place.
# Inputs: $1=nameref to output string, $2=size in KiB
# Outputs: sets referenced variable
# Returns: 0
_data__kb_to_mb() {
    local -n _dktm_out="$1"
    printf -v _dktm_out '%d.%d' "$(( $2 / 1024 ))" "$(( ($2 * 10 / 1024) % 10 ))"
}

# Commit one parsed systemctl show property block into service metadata maps.
# Inputs: $1=nameref to block associative array
# Outputs: updates STATE_SVC_ACTIVE, STATE_SVC_UNIT, STATE_SVC_DESC, STATE_SVC_PID, STATE_MEM_USAGE; clears block map
# Returns: 0
_data__commit_unit_block() {
    local -n _dcub_block="$1"

    local _dcub_id="${_dcub_block[Id]:-}"
    if [[ -z "$_dcub_id" ]]; then
        _dcub_block=()
        return 0
    fi

    # MemoryCurrent covers all processes of the service. It is "[not set]" when the
    # service is stopped or systemd does not count its memory.
    local _dcub_mem="0.0"
    if [[ "${_dcub_block[MemoryCurrent]:-}" =~ ^[0-9]{1,15}$ ]]; then
        _data__kb_to_mb _dcub_mem "$(( _dcub_block[MemoryCurrent] / 1024 ))"
    fi

    local _dcub_unit="${_dcub_block[UnitFileState]:-disabled}"
    if [[ "${_dcub_block[LoadState]:-}" == "not-found" ]]; then
        _dcub_unit="not-found"
    fi

    # Names lists the main name and all aliases. Any of them can be in our list.
    local _dcub_name=""
    for _dcub_name in ${_dcub_block[Names]:-$_dcub_id}; do
        _dcub_name="${_dcub_name%.service}"
        [[ -n "${STATE_SVC_ACTIVE[$_dcub_name]+set}" ]] || continue
        # shellcheck disable=SC2034
        STATE_SVC_ACTIVE["$_dcub_name"]="${_dcub_block[ActiveState]:-inactive}"
        # shellcheck disable=SC2034
        STATE_SVC_UNIT["$_dcub_name"]="$_dcub_unit"
        STATE_SVC_DESC["$_dcub_name"]="${_dcub_block[Description]:-No description available}"
        STATE_SVC_PID["$_dcub_name"]="${_dcub_block[MainPID]:-0}"
        STATE_MEM_USAGE["$_dcub_name"]="$_dcub_mem"
    done

    _dcub_block=()
}

# Query batched systemd unit properties and process metrics (CPU/RSS) for all services.
# Inputs: none
# Outputs: updates STATE_SVC_* and STATE_CPU_USAGE / STATE_MEM_USAGE, then calls data__filter_services
# Returns: 0, or 1 with an error status if systemctl failed
data__refresh() {
    local rc=0
    local -a all_query=("${STATE_USER_SERVICES[@]+"${STATE_USER_SERVICES[@]}"}")
    local s=""

    for s in "${STATE_SYSTEMCTL_SERVICES[@]+"${STATE_SYSTEMCTL_SERVICES[@]}"}"; do
        data__is_pinned "$s" || all_query+=("$s")
    done

    for s in "${all_query[@]+"${all_query[@]}"}"; do
        # shellcheck disable=SC2034
        STATE_SVC_ACTIVE["$s"]="unknown"
        # shellcheck disable=SC2034
        STATE_SVC_UNIT["$s"]="unknown"
        STATE_SVC_DESC["$s"]="Service metadata unavailable"
        STATE_SVC_PID["$s"]="0"
        # shellcheck disable=SC2034
        STATE_CPU_USAGE["$s"]="0.0"
        STATE_MEM_USAGE["$s"]="0.0"
    done

    if (( ${#all_query[@]} > 0 )); then
        local -A block_props=()
        local props="" reason="" line="" k="" v=""

        if ! props=$(systemctl show --property=Id,Names,LoadState,ActiveState,UnitFileState,Description,MainPID,MemoryCurrent \
            -- "${all_query[@]}" 2>&1); then
            util__first_error reason "$props"
            state__set_status "Status: Error: Cannot read the state of services: ${reason}" error
            rc=1
        fi

        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            if [[ -z "$line" ]]; then
                _data__commit_unit_block block_props
                continue
            fi
            if [[ "$line" == ?*=* ]]; then
                k="${line%%=*}"
                v="${line#*=}"
                # Passed by nameref to _data__commit_unit_block
                # shellcheck disable=SC2034
                block_props["$k"]="$v"
            fi
        done <<< "$props"
        _data__commit_unit_block block_props

        local pid_list="" pid="" cpu="" rss=""
        local -A cpu_by_pid=() rss_by_pid=()
        for s in "${all_query[@]}"; do
            pid="${STATE_SVC_PID[$s]}"
            if [[ "$pid" != "0" ]]; then
                pid_list+="${pid_list:+,}${pid}"
            fi
        done

        if [[ -n "$pid_list" ]]; then
            while read -r pid cpu rss; do
                cpu_by_pid["$pid"]="$cpu"
                rss_by_pid["$pid"]="$rss"
            done < <(ps -o pid=,%cpu=,rss= -p "$pid_list" 2>/dev/null || true)
        fi

        for s in "${all_query[@]}"; do
            pid="${STATE_SVC_PID[$s]}"
            [[ -n "${cpu_by_pid[$pid]+set}" ]] || continue
            # shellcheck disable=SC2034
            STATE_CPU_USAGE["$s"]="${cpu_by_pid[$pid]}"
            # Main process only: used when systemd gave no number
            if [[ "${STATE_MEM_USAGE[$s]}" == "0.0" ]]; then
                _data__kb_to_mb rss "${rss_by_pid[$pid]}"
                STATE_MEM_USAGE["$s"]="$rss"
            fi
        done
    fi

    data__filter_services
    return "$rc"
}
