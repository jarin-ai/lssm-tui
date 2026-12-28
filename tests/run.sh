#!/usr/bin/env bash
# Self-check. Run: ./tests/run.sh
# systemctl, sudo and getent are faked and the home folder is temporary,
# so no real service or config file is touched. Stops at the first failure.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
unset SUDO_USER SUDO_UID SUDO_GID
export LC_ALL=C.UTF-8

# Exported, so that the fakes also work inside the app started by run_app
export TMP
export UNITS="alpha beta gamma delta"
export MEMORY="[not set]"  # MemoryCurrent of every service
export ACTIVE=active       # ActiveState of every service
export STARTUP=enabled      # UnitFileState of every service
export LIST_ERROR=""        # When set, listing the services fails with this text
export SHOW_ERROR=""        # When set, reading the state of the services fails with this text
export ACTION_WARNING=""    # Printed by every service action that works
export ACTION_ERROR=""     # When set, every service action fails with this text

getent() { printf 'u:x:1000:1000::%s:/bin/bash\n' "$TMP"; }
sudo() { "$@"; }
# shellcheck disable=SC2032  # sudo is faked too, so it can call this function
systemctl() {
    local arg="" options=1
    case "$1" in
        list-unit-files)
            [[ ! -e "$TMP/stty" ]] || stty -a < /dev/tty >> "$TMP/stty"
            [[ -z "$LIST_ERROR" ]] || { printf '%s\n' "$LIST_ERROR" >&2; return 1; }
            # shellcheck disable=SC2086  # one line per name
            printf '%s.service enabled enabled\n' $UNITS
            ;;
        show)
            [[ -z "$SHOW_ERROR" ]] || { printf '%s\n' "$SHOW_ERROR" >&2; return 1; }
            shift
            for arg in "$@"; do
                if (( options == 1 )); then
                    [[ "$arg" != -- ]] || options=0
                    case "$arg" in
                        --|--property=*|--no-pager) continue ;;
                        -*) return 1 ;;
                    esac
                fi
                if [[ "$arg" == missing ]]; then
                    printf 'Id=missing.service\nLoadState=not-found\nActiveState=inactive\nUnitFileState=\nMainPID=0\n\n'
                    continue
                fi
                # Like the real one, stops at a template name, a number (a job id) and a name that is too long
                [[ "$arg" != *@ && "$arg" != @* && "$arg" == *[!0-9]* ]] && (( ${#arg} < 248 )) || return 1
                if [[ "$arg" == alpha-alias ]]; then
                    printf 'Names=alpha.service alpha-alias.service\n'
                    arg="alpha"
                fi
                printf 'Id=%s.service\nDescription=about %s\nActiveState=%s\nUnitFileState=%s\nMainPID=%s\nMemoryCurrent=%s\n\n' "$arg" "$arg" "$ACTIVE" "$STARTUP" "$$" "$MEMORY"
            done
            ;;
        *)
            printf '%s\n' "$*" >> "$TMP/actions"
            [[ ! -e "$TMP/stty" ]] || stty -a < /dev/tty >> "$TMP/stty"
            [[ ! -e "$TMP/block" ]] || read -r < "$TMP/block"    # Waits until the test writes to the pipe
            [[ "$1" != is-enabled ]] || printf '%s\n' "$STARTUP"
            [[ -z "$ACTION_ERROR" ]] || { printf '%s\nmore details\n' "$ACTION_ERROR" >&2; return 1; }
            [[ -z "$ACTION_WARNING" ]] || printf '%s\n' "$ACTION_WARNING" >&2
            ;;
    esac
}

export -f getent sudo systemctl

# --help loads every function without starting the TUI
# shellcheck source=service_manager.sh
source ./service_manager.sh --help > /dev/null

check() {
    if [[ "$2" != "$3" ]]; then
        printf 'FAIL %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3" >&2
        exit 1
    fi
    printf 'ok   %s\n' "$1"
}

# Each test runs in a subshell, because the path constants are readonly.
begin() {
    rm -rf "$TMP/.config" "$TMP/.local"
    mkdir -p "$TMP/.config/service_manager"
    constants__init_paths "${1:-}" "${2:-}" ""
    data__load_services
    scripts__load
    data__refresh
}

check_key() {
    local key=""
    input__read_key key < <(printf '%b' "$1")
    check "key $1" "$2" "$key"
}

# Run the app in a terminal. Keys come from stdin, the screen goes to $TMP/screen and the
# terminal settings before and after to $TMP/stty_before and $TMP/stty_after.
run_app() {
    # shellcheck disable=SC2016  # the inner shell expands it
    SHELL="$BASH" TERM=xterm-256color timeout 30 script -qec \
        'stty -a > "$TMP/stty_before"; ./service_manager.sh; rc=$?; stty -a > "$TMP/stty_after"; exit $rc' \
        /dev/null > "$TMP/screen"
}

# Wait until $1 is on the screen of run_app for the $2nd time (default 1).
wait_screen() {
    local try=0
    for (( try=0; try < 200; try++ )); do
        (( $(grep -aoF -- "$1" "$TMP/screen" | wc -l) < ${2:-1} )) || return 0
        sleep 0.05
    done
    printf 'FAIL "%s" did not appear on the screen\n' "$1" >&2
    return 1
}

# An unknown key must be ignored as a whole and leave nothing behind.
check_ignored() {
    local key="" rest=""
    {
        input__read_key key
        IFS= read -r -t 0.05 rest || true
    } < <(printf '%b' "$1")
    check "key $1 is ignored" "IGNORE:" "$key:$rest"
}

# --- Start ---
ln -s "$PWD/service_manager.sh" "$TMP/lssm"
check "starts through a symlink" "Usage: service_manager.sh [OPTIONS]" "$("$TMP/lssm" --help 2>&1 | head -n 1)"

check "an option is not taken as a path" "Error: --config requires a path argument." "$(./service_manager.sh --config --no-log 2>&1 | head -n 1)"

# --- Keys ---
check_key '\e[A' UP
check_key '\e[B' DOWN
check_key '\eOC' RIGHT
check_key '\e[H' HOME
check_key '\e[4~' END
check_key '\e' ESC
check_key '\n' ENTER
check_key '\x7f' BACKSPACE
check_key 'q' q
check_ignored '\e[1;5A'    # Ctrl+Up
check_ignored '\e[1;5C'    # Ctrl+Right
check_ignored '\e[1;2Q'    # Shift+F2
check_ignored '\e[3~'      # Delete
check_ignored '\e[6~'      # PageDown
check_ignored '\e[15~'     # F5
check_ignored '\eOP'       # F1
check_key '\eOA' UP
check_key '\eOB' DOWN
check_key '\eOD' LEFT
check_key '\eOH' HOME
check_key '\eOF' END
check_key '\e[D' LEFT
check_key '\e[1~' HOME
check_ignored '\ex'        # Alt+x
check_key '\e\e' ESC       # Esc pressed twice
check_ignored '\e\e[A'     # Alt+Up in some terminals
check_ignored '\e\eOC'     # Alt+Right in some terminals

input__read_key key < <(printf '\e'; sleep 0.1; printf '[A')
check "an arrow key split by a slow connection is still an arrow" "UP" "$key"

if input__read_key key < /dev/null; then eof="key"; else eof="end"; fi
check "end of input is reported" "end" "$eof"

# --- Services config ---
(
    begin
    data__add_to_user_config gamma
    data__add_to_user_config beta
    data__load_services
    data__filter_services
    check "pins survive a reload, sorted, on top" "beta gamma alpha delta" "${STATE_VISIBLE_SERVICES[*]}"
    data__remove_from_user_config beta
    data__load_services
    check "unpin survives a reload" "gamma" "${STATE_USER_SERVICES[*]}"
)

(
    begin "$TMP/new/cfg/services.conf" "$TMP/new/log/audit.log"
    data__add_to_user_config gamma
    check "--config in a new folder is written" "gamma" "$(cat "$TMP/new/cfg/services.conf")"
    check "--log in a new folder is written" "1" "$(wc -l < "$TMP/new/log/audit.log")"
)

# Being root in a user namespace is enough, because chown is faked
as_root=(env)
(( EUID == 0 )) || as_root=(unshare -r)
if "${as_root[@]}" true 2>/dev/null; then
    # shellcheck disable=SC2016  # the inner shell expands it
    owned=$(cd "$TMP" && SUDO_USER=u SUDO_UID=0 SUDO_GID=0 "${as_root[@]}" "$BASH" -c '
        source "$1/service_manager.sh" --help > /dev/null
        chown() { printf "%s\n" "${*: -1}"; }
        constants__init_paths own/my.conf own/my.log ""
        data__add_to_user_config gamma' _ "$OLDPWD" | sort -u)
    check "files created under sudo are given back, also with a relative path" "$TMP/own"$'\n'"$TMP/own/my.conf"$'\n'"$TMP/own/my.log" "$owned"
    rm -r "$TMP/own"
else
    printf 'skip files created under sudo are given back (no user namespaces)\n'
fi

(
    begin
    # A folder in place of the file makes every write fail, even for root.
    mkdir "$CONFIG_FILE" "$SCRIPTS_CONFIG_FILE"
    data__add_to_user_config gamma
    check "failed pin is reported" "Status: Error: Cannot write ${CONFIG_FILE}" "$STATE_CURRENT_STATUS"
    check "failed pin is not kept" "0" "${#STATE_USER_SERVICES[@]}"
    scripts__add_to_config backup /opt/backup.sh
    check "failed script add is reported" "Status: Error: Cannot write ${SCRIPTS_CONFIG_FILE}" "$STATE_CURRENT_STATUS"
    check "failed script add is not kept" "0" "${#STATE_SCRIPTS_NAMES[@]}"
)

(
    begin
    printf '# web\nnginx\n\n  # databases\nmysql\n' > "$CONFIG_FILE"
    printf '# nightly\nbackup=/opt/backup.sh\n' > "$SCRIPTS_CONFIG_FILE"
    data__load_services
    scripts__load
    data__add_to_user_config gamma
    scripts__add_to_config cleanup /opt/cleanup.sh
    check "comments in services.conf are kept" $'# web\n# databases\ngamma\nmysql\nnginx' "$(cat "$CONFIG_FILE")"
    check "comments in scripts.conf are kept" $'# nightly\nbackup=/opt/backup.sh\ncleanup=/opt/cleanup.sh' "$(cat "$SCRIPTS_CONFIG_FILE")"
)

(
    begin
    scripts__add_to_config 'a=b' /opt/x.sh
    scripts__add_to_config '#c' /opt/x.sh
    scripts__add_to_config 'd:/e' /opt/x.sh
    check "script names that would not load back are refused" "0" "${#STATE_SCRIPTS_NAMES[@]}"
)

(
    begin
    printf '.service\nbeta\n' > "$CONFIG_FILE"
    data__load_services || true
    check "a line without a name is skipped" "beta" "${STATE_USER_SERVICES[*]}"
)

# root can read every file
(( EUID == 0 )) || (
    begin
    printf 'beta\n' > "$CONFIG_FILE"
    printf 'job=/opt/1.sh\n' > "$SCRIPTS_CONFIG_FILE"
    chmod 200 "$CONFIG_FILE" "$SCRIPTS_CONFIG_FILE"
    _sm__handle_nav_key r
    check "an unreadable services.conf is reported" "Status: Error: Cannot read ${CONFIG_FILE}" "$STATE_CURRENT_STATUS"
    data__add_to_user_config gamma
    _sm__switch_view scripts
    check "an unreadable scripts.conf is reported" "Status: Error: Cannot read ${SCRIPTS_CONFIG_FILE}" "$STATE_CURRENT_STATUS"
    scripts__add_to_config new /opt/new.sh
    scripts__remove_from_config job /opt/1.sh
    chmod 600 "$CONFIG_FILE" "$SCRIPTS_CONFIG_FILE"
    check "an unreadable services.conf is not overwritten" "beta" "$(cat "$CONFIG_FILE")"
    check "an unreadable scripts.conf is not overwritten" "job=/opt/1.sh" "$(cat "$SCRIPTS_CONFIG_FILE")"
)

(
    begin
    printf 'one=/opt/1.sh\n' > "$CONFIG_DIR/real.conf"
    chmod 640 "$CONFIG_DIR/real.conf"
    ln -s real.conf "$SCRIPTS_CONFIG_FILE"
    scripts__add_to_config two /opt/2.sh
    check "a symlinked config file stays a symlink" "real.conf" "$(readlink "$SCRIPTS_CONFIG_FILE")"
    check "saving keeps the file permissions" "640" "$(stat -c %a "$CONFIG_DIR/real.conf")"
    # A file size limit stops the write halfway, like a full disk
    printf -v long '%05000d' 0
    status=$(trap '' XFSZ; ulimit -f 1; scripts__add_to_config big "/opt/$long.sh"; echo "$STATE_CURRENT_STATUS")
    check "a failed save is reported" "Status: Error: Cannot write ${SCRIPTS_CONFIG_FILE}" "$status"
    check "a failed save keeps the old file" $'one=/opt/1.sh\ntwo=/opt/2.sh' "$(cat "$SCRIPTS_CONFIG_FILE")"
    check "a failed save leaves no temporary file" "real.conf scripts.conf" "$(cd "$CONFIG_DIR" && echo *)"
)

(
    begin
    printf 'one=/opt/1.sh\n/opt/noname.sh\nempty=\n' > "$SCRIPTS_CONFIG_FILE"
    scripts__add_to_config two /opt/2.sh
    check "lines in scripts.conf that cannot be used are kept" $'/opt/noname.sh\nempty=\none=/opt/1.sh\ntwo=/opt/2.sh' "$(cat "$SCRIPTS_CONFIG_FILE")"
)

(
    begin
    printf 'one:/opt/a=b.sh\ntwo : ~/2.sh\ndb:dump=/opt/3.sh\nfour:4.sh\n' > "$SCRIPTS_CONFIG_FILE"
    scripts__load
    check "script names are read from both formats" "one two db:dump four" "${STATE_SCRIPTS_NAMES[*]}"
    # shellcheck disable=SC2088
    check "script paths are read from both formats" "/opt/a=b.sh ~/2.sh /opt/3.sh 4.sh" "${STATE_SCRIPTS_PATHS[*]}"
)

# --- Cursor ---
(
    begin
    STATE_SERVICES_ROW=2
    _sm__handle_nav_key a
    check "cursor follows a pinned service" "gamma" "${STATE_VISIBLE_SERVICES[STATE_SERVICES_ROW]}"
    _sm__handle_nav_key x
    check "cursor follows an unpinned service" "gamma" "${STATE_VISIBLE_SERVICES[STATE_SERVICES_ROW]}"
    STATE_SEARCH_QUERY="alpha"
    data__filter_services
    check "cursor stays inside a shorter list" "alpha" "${STATE_VISIBLE_SERVICES[STATE_SERVICES_ROW]}"
)

(
    begin
    printf 'one=/opt/1.sh\ntwo=/opt/2.sh\nthree=/opt/3.sh\n' > "$SCRIPTS_CONFIG_FILE"
    STATE_SEARCH_QUERY="2.sh"
    scripts__load
    STATE_SEARCH_QUERY=""
    scripts__filter
    check "cursor stays on the same script after a search" "1" "$STATE_SCRIPTS_ROW"
    STATE_SEARCH_QUERY="nothing"
    scripts__filter
    check "cursor is on the first row of an empty list" "0" "$STATE_SCRIPTS_ROW"
)

(
    begin
    printf 'one=/opt/1.sh\ntwo=/opt/2.sh\n' > "$SCRIPTS_CONFIG_FILE"
    _sm__switch_view scripts
    _sm__handle_nav_key END
    printf 'zero=/opt/0.sh\none=/opt/1.sh\ntwo=/opt/2.sh\nthree=/opt/3.sh\n' > "$SCRIPTS_CONFIG_FILE"
    _sm__handle_nav_key r
    check "cursor stays on the same script after a reload" "2" "$STATE_SCRIPTS_ROW"
    _sm__handle_nav_key x
    check "cursor moves to the next script after a removal" "three" "${STATE_SCRIPTS_NAMES[STATE_VISIBLE_SCRIPTS[STATE_SCRIPTS_ROW]]}"
)

(
    begin
    for key in a $'\x15' ' ' č; do
        _sm__handle_search_key "$key"
    done
    check "control keys do not get into the search" "a č" "$STATE_SEARCH_QUERY"
)

(
    begin
    _sm__handle_nav_key f
    _sm__handle_search_key ESC
    check "Esc in the search returns the focus to the list" "list" "$STATE_FOCUS_AREA"
)

(
    begin
    printf 'one=/opt/1.sh\n' > "$SCRIPTS_CONFIG_FILE"
    _sm__handle_nav_key RIGHT
    _sm__switch_view scripts
    _sm__handle_nav_key RIGHT
    check "right in the scripts view keeps the selected service button" "1" "$STATE_SELECTED_BTN"
    _sm__handle_nav_key LEFT
    check "left in the scripts view keeps the selected service button" "1" "$STATE_SELECTED_BTN"
)

# --- Service data ---
(
    begin
    printf 'alpha-alias\n' > "$CONFIG_FILE"
    data__load_services
    data__refresh
    check "a service pinned by its alias shows its state" "active" "${STATE_SVC_ACTIVE[alpha-alias]}"
)

(
    begin
    printf 'missing\n' > "$CONFIG_FILE"
    data__load_services
    data__refresh
    check "a pinned service that does not exist is shown as such" "not-found" "${STATE_SVC_UNIT[missing]}"
)

(
    begin
    printf -v long '%0300d' 0
    for name in --bogus getty@ foo@.timer @x 1234 "a$long" 'php*' 'nginx # web'; do
        printf '%s\nbeta\n' "$name" > "$CONFIG_FILE"
        _sm__handle_nav_key r
        check "a pinned name systemd refuses does not hide other services: ${name:0:12}" "active" "${STATE_SVC_ACTIVE[alpha]}"
        check "and is reported" "Status: Error: Not a service name in services.conf: ${name}" "$STATE_CURRENT_STATUS"
        check "and is not in the list" "beta" "${STATE_USER_SERVICES[*]}"
    done
    data__add_to_user_config gamma
    check "and stays in the file" $'nginx # web\nbeta\ngamma' "$(cat "$CONFIG_FILE")"
    printf '%s\n' 'snap-a\x2db' user@1000 docker.socket > "$CONFIG_FILE"
    data__load_services
    check "names with special characters are accepted" 'docker.socket snap-a\x2db user@1000' "${STATE_USER_SERVICES[*]}"
)

(
    begin
    UNITS+=" epsilon"
    printf 'delta\n' > "$CONFIG_FILE"
    _sm__handle_nav_key r
    check "refresh finds new services and config edits" "delta alpha beta gamma epsilon" "${STATE_VISIBLE_SERVICES[*]}"
    printf 'beta\n' >> "$CONFIG_FILE"
    data__add_to_user_config gamma
    check "pinning keeps edits made outside the app" "beta delta gamma" "${STATE_USER_SERVICES[*]}"
    printf 'zeta\n' >> "$CONFIG_FILE"
    _sm__handle_nav_key a
    check "a service pinned outside the app shows its state after a pin" "active" "${STATE_SVC_ACTIVE[zeta]:-}"
    printf 'eta\n' >> "$CONFIG_FILE"
    _sm__handle_nav_key x
    check "a service pinned outside the app shows its state after an unpin" "active" "${STATE_SVC_ACTIVE[eta]:-}"
)

(
    begin
    check "memory falls back to the main process" "yes" "$([[ "${STATE_MEM_USAGE[alpha]}" != "0.0" ]] && echo yes)"
    MEMORY=1310720000
    data__refresh
    check "memory is that of the whole service" "1250.0" "${STATE_MEM_USAGE[alpha]}"
)

(
    begin
    LIST_ERROR="System has not been booted with systemd."
    _sm__handle_nav_key r
    check "a failure to list the services is reported" "Status: Error: Cannot list services: System has not been booted with systemd." "$STATE_CURRENT_STATUS"
    check "an empty list without a filter does not mention one" "1" "$(draw__ui | grep -c '(No services found)')"
    STATE_SEARCH_QUERY="x"
    check "an empty list with a filter mentions it" "1" "$(draw__ui | grep -c '(No services match search filter)')"
    LIST_ERROR="./source.d/04_data.sh: line 1: systemctl: command not found"
    data__load_services || true
    check "a missing systemctl is reported" "Status: Error: Cannot list services: systemctl: command not found" "$STATE_CURRENT_STATUS"
)

(
    begin
    SHOW_ERROR="Failed to connect to bus"
    expected="Status: Error: Cannot read the state of services: Failed to connect to bus"
    _sm__handle_nav_key r
    check "a failed refresh is reported" "$expected" "$STATE_CURRENT_STATUS"
    state__set_status ""
    _sm__switch_view services
    check "a failed refresh is reported when the view changes" "$expected" "$STATE_CURRENT_STATUS"
    actions__execute_service_action alpha restart > /dev/null
    check "a failed refresh does not hide the result of an action" "Status: Success: 'alpha' restarted." "$STATE_CURRENT_STATUS"
    printf 'delta\n' > "$CONFIG_FILE"
    LIST_ERROR="$SHOW_ERROR"
    _sm__handle_nav_key r
    check "and the pinned services stay in the list" "delta" "${STATE_VISIBLE_SERVICES[*]}"
)

(
    begin
    audit__log SCRIPT_RUN 'a" RESULT="SUCCESS' FAILURE 'Path is C:\'
    check "quotes and backslashes in the log are escaped" 'ACTION="SCRIPT_RUN" TARGET="a\" RESULT=\"SUCCESS" RESULT="FAILURE" DETAILS="Path is C:\\"' "$(tail -n 1 "$LOG_FILE" | cut -d ' ' -f 3-)"
)

# --- Service actions ---
(
    begin
    actions__execute_service_action alpha enable > /dev/null
    check "past tense of enable" "Status: Success: 'alpha' enabled." "$STATE_CURRENT_STATUS"
    actions__execute_service_action alpha restart > /dev/null
    check "past tense of restart" "Status: Success: 'alpha' restarted." "$STATE_CURRENT_STATUS"
    STARTUP=static
    actions__execute_service_action alpha enable > /dev/null
    check "enabling a service without install settings is a failure" "Status: Error: 'alpha' has no install settings, so it cannot be enabled." "$STATE_CURRENT_STATUS"
    check "and is logged as one" "1" "$(grep -c 'ACTION="enable".*RESULT="FAILURE"' "$LOG_FILE")"
    ACTION_ERROR="Unit alpha.service is masked."
    actions__execute_service_action alpha start > /dev/null
    check "failed action shows the reason" "Status: Error: Unit alpha.service is masked." "$STATE_CURRENT_STATUS"
    ACTION_ERROR=$'Warning: The unit file changed on disk.\nJob for alpha.service failed.'
    actions__execute_service_action alpha start > /dev/null
    check "a warning does not hide the reason" "Status: Error: Job for alpha.service failed." "$STATE_CURRENT_STATUS"
    ACTION_ERROR="/opt/lssm-tui/source.d/06_modals.sh: line 73: sudo: command not found"
    actions__execute_service_action alpha start > /dev/null
    check "a missing sudo is reported" "Status: Error: sudo: command not found" "$STATE_CURRENT_STATUS"
)

(
    begin
    ACTION_WARNING=$'Stopping \'alpha.service\', but its triggering units are still active:\nalpha.socket\nalpha.path'
    actions__execute_service_action alpha stop <<< y > /dev/null
    check "units that can start a stopped service again are shown" "Status: Success: 'alpha' stopped, but can be started by: alpha.socket alpha.path" "$STATE_CURRENT_STATUS"
    ACTION_WARNING="Warning: The unit file changed on disk."
    actions__execute_service_action alpha stop <<< y > /dev/null
    check "other output of a stop is not taken for units" "Status: Success: 'alpha' stopped." "$STATE_CURRENT_STATUS"
)

(
    begin
    : > "$TMP/actions"
    actions__execute_service_action --now restart > /dev/null
    modals__show_status --now <<< "" > /dev/null
    check "a service name is never taken as an option" $'restart -- --now\nstatus --no-pager -- --now' "$(cat "$TMP/actions")"
)

(
    # A crashed service that waits for its automatic restart is "activating".
    ACTIVE=activating
    begin
    check "a restarting service offers stop" "4" "$(draw__ui | grep -c '\[stop\]')"
    _sm__execute_enter_action <<< y > /dev/null
    check "a restarting service can be stopped" "Status: Success: 'alpha' stopped." "$STATE_CURRENT_STATUS"
)

(
    begin
    while read -r ACTIVE STARTUP expected; do
        data__refresh
        shown=$(draw__ui | grep 'alpha  ' | sed $'s/\e\\[[0-9;]*m//g' | grep -o '\[[a-z]*\]' | tr -d '[]' | paste -sd ' ')
        check "buttons of a service that is ${ACTIVE} and ${STARTUP}" "$expected" "$shown"
        : > "$TMP/actions"
        for STATE_SELECTED_BTN in 0 1 2; do
            _sm__execute_enter_action <<< y > /dev/null
        done
        check "and the actions they run" "$expected" "$(grep -v is-enabled "$TMP/actions" | cut -d ' ' -f 1 | paste -sd ' ')"
    done <<< $'active enabled stop restart disable\ninactive disabled start restart enable\nactive masked stop restart enable'
)

# --- Scripts config ---
(
    begin
    scripts__add_to_config backup /opt/backup.sh
    scripts__add_to_config cleanup /opt/cleanup.sh
    scripts__remove_from_config backup /opt/backup.sh
    scripts__load
    check "scripts survive a reload" "cleanup=/opt/cleanup.sh" "${STATE_SCRIPTS_NAMES[*]}=${STATE_SCRIPTS_PATHS[*]}"
)

(
    begin
    printf 'one=/opt/1.sh\n' >> "$SCRIPTS_CONFIG_FILE"
    scripts__add_to_config two /opt/2.sh
    check "adding a script keeps edits made outside the app" $'one=/opt/1.sh\ntwo=/opt/2.sh' "$(cat "$SCRIPTS_CONFIG_FILE")"
    printf 'three=/opt/3.sh\n' >> "$SCRIPTS_CONFIG_FILE"
    scripts__remove_from_config one /opt/1.sh
    check "removing a script keeps edits made outside the app" $'two=/opt/2.sh\nthree=/opt/3.sh' "$(cat "$SCRIPTS_CONFIG_FILE")"
)

(
    begin
    printf 'job=/opt/1.sh\njob=/opt/2.sh\n' > "$SCRIPTS_CONFIG_FILE"
    _sm__switch_view scripts
    STATE_SCRIPTS_ROW=1
    _sm__handle_nav_key x
    check "only the selected one of two scripts with the same name is removed" "job=/opt/1.sh" "$(cat "$SCRIPTS_CONFIG_FILE")"
)

(
    begin
    mkdir -p "$TMP/release-1"
    ln -sfn release-1 "$TMP/current"
    scripts__add_prompt <<< $'deploy\n~/x/../current/deploy.sh' > /dev/null
    check "a script added through a symlink keeps that path" "$TMP/current/deploy.sh" "${STATE_SCRIPTS_PATHS[0]}"
)

(
    begin
    printf 'echo "hello from home"\n' > "$TMP/home.sh"
    printf 'job=~/home.sh\n' > "$SCRIPTS_CONFIG_FILE"
    _sm__switch_view scripts
    check "a path with ~ in scripts.conf is run" "1" "$(_sm__execute_enter_action <<< "" | grep -c '^hello from home')"
    # shellcheck disable=SC2088
    check "and stays as it is in the file" "~/home.sh" "${STATE_SCRIPTS_PATHS[0]}"
    scripts__add_prompt <<< $'other\n~bob/x.sh' > /dev/null
    check "~bob is not the home folder of the user" "$PWD/~bob/x.sh" "${STATE_SCRIPTS_PATHS[1]}"
)

# --- Help and texts ---
(
    begin
    for key in ESC h; do
        _sm__handle_nav_key h > /dev/null
        _sm__handle_help_key "$key" > /dev/null
        check "$key closes help" "0" "$STATE_HELP_MODE"
    done
    CLI_NO_LOG=1
    mkdir -p "${LOG_FILE%/*}"
    touch "$LOG_FILE"
    actions__clear_config_logs <<< y > /dev/null
    check "clear with --no-log does not claim to delete the log" "Status: Config files deleted." "$STATE_CURRENT_STATUS"
    check "clear with --no-log keeps the log" "yes" "$([[ -f "$LOG_FILE" ]] && echo yes)"
)

(
    begin
    # A folder in place of the file cannot be deleted by rm -f, even for root.
    mkdir "$CONFIG_FILE"
    actions__clear_config_logs <<< y > /dev/null
    check "failed clear is reported" "Status: Error: Cannot delete ${CONFIG_FILE}" "$STATE_CURRENT_STATUS"
    check "failed clear is logged as a failure" "1" "$(grep -c 'ACTION="CLEAR".*RESULT="FAILURE"' "$LOG_FILE")"
)

# --- Drawing ---
(
    begin
    check "the info line shows the selected service" "1" "$(_draw__info_area 9 | grep -c 'alpha: about alpha')"
    STATE_HELP_MODE=1
    check "the info line shows the visible help lines" "1" "$(_draw__info_area 9 | grep -c 'Lines 1-9 of 18')"
    STATE_SEARCH_MODE=1
    STATE_SEARCH_QUERY="abc"
    check "the action bar shows the search" "1" "$(_draw__action_bar | sed $'s/\e\\[[0-9;]*m//g' | grep -c 'Search: abc_')"
)

(
    begin
    data__add_to_user_config alpha
    draw__ui > "$TMP/screen"
    check "a successful change is green" "1" "$(grep -cF "${COLOR_SUCCESS}  Status: 'alpha' pinned" "$TMP/screen")"
    data__remove_from_user_config Error-reporter
    draw__ui > "$TMP/screen"
    check "a name in a message does not change its color" "1" "$(grep -cF "${COLOR_PRIMARY}  Status: 'Error-reporter' is not pinned" "$TMP/screen")"
    _data__load_systemctl_services() { state__set_status "Status: Error: broken" error; return 1; }
    data__load_services || true
    draw__ui > "$TMP/screen"
    check "an error is red" "1" "$(grep -cF "${COLOR_ERROR}${COLOR_BOLD}  Status: Error" "$TMP/screen")"
)

(
    begin
    for n in {01..30}; do
        STATE_SCRIPTS_NAMES+=("job$n")
        STATE_SCRIPTS_PATHS+=("/opt/$n.sh")
    done
    scripts__filter
    STATE_SCRIPTS_ROW=29
    _draw__scripts_list 9 > "$TMP/screen"
    STATE_SEARCH_QUERY="job0"
    scripts__filter
    _draw__scripts_list 9 > "$TMP/screen"
    check "all 9 matches are visible after a search from the end" "9" "$(grep -c '\[run\]' "$TMP/screen")"
)

(
    UNITS="systemd-networkd-wait-online"
    begin
    draw__ui > "$TMP/screen"
    check "full service name is visible (description)" "1" "$(grep -c 'systemd-networkd-wait-online: about' "$TMP/screen")"
    STATE_INFO_MODE=1
    draw__ui > "$TMP/screen"
    check "full service name is visible (metrics)" "1" "$(grep -c 'systemd-networkd-wait-online | CPU' "$TMP/screen")"
)

(
    begin
    scripts__add_to_config 'záloha dat' '/home/u/zálohování.sh'
    STATE_CURRENT_VIEW="scripts"
    STATE_SEARCH_QUERY="záloha"
    scripts__filter
    draw__ui | sed $'s/\e\\[[0-9;]*[A-Za-z]//g' > "$TMP/screen"
    check "every row has the same width, also with accents" "78" "$(while read -r line; do echo "${#line}"; done < "$TMP/screen" | sort -u)"
    check "an active filter is shown" "1" "$(grep -c 'filter: záloha' "$TMP/screen")"
    STATE_TERM_COLS=60
    check "a small window gets a message" "1" "$(draw__ui | grep -c 'Window too small: 60x24, need 78x19')"
)

(
    begin
    _sm__install_traps
    sent=0
    util__clamp_list_rows() { (( sent++ )) || kill -WINCH "$BASHPID"; printf -v "$2" 9; }
    draw__ui > "$TMP/screen"
    check "a resize does not interrupt drawing" "22" "$(wc -l < "$TMP/screen")"
    key=""
    input__read_key key < /dev/null
    check "a resize is handled before the next key" "RESIZE" "$key"
)

# --- In a terminal ---
(
    begin
    printf 'echo started\nsleep 20\n' > "$TMP/slow.sh"
    scripts__add_to_config slow "$TMP/slow.sh"
    : > "$TMP/screen"
    rc=0
    {
        wait_screen "Status: Ready."
        printf '\e[Ba'
        wait_screen "'beta' pinned to top."
        printf 's'
        wait_screen "Scripts view active."
        printf '\r'
        wait_screen "started"
        printf '\x03'
        wait_screen "Script exited with code 130."
        printf '\r'
        wait_screen "Scripts view active." 2
        printf 'q'
    } | run_app || rc=$?
    check "the app runs in a terminal and quits with q" "0" "$rc"
    check "keys act on the selected service" "beta" "$(cat "$CONFIG_FILE")"
    check "quitting restores the terminal settings" "$(cat "$TMP/stty_before")" "$(cat "$TMP/stty_after")"
    check "quitting leaves the alternate screen and shows the cursor" "yes" "$([[ "$(cat "$TMP/screen")" == *$'\e[?25h'*$'\e[?1049l'* ]] && echo yes)"
)

(
    begin
    mkfifo "$TMP/block"
    : > "$TMP/screen"
    : > "$TMP/actions"
    {
        wait_screen "Status: Ready."
        printf '\e[C\r'
        wait_screen "Running: systemctl restart alpha"
        printf '\r\r'
        sleep 0.2
        echo > "$TMP/block"
        rm "$TMP/block"
        wait_screen "'alpha' restarted."
        sleep 0.2
        printf 'q'
    } | run_app
    check "keys pressed during an action do not repeat it" "restart -- alpha" "$(cat "$TMP/actions")"
)

(
    begin
    mkfifo "$TMP/block"
    : > "$TMP/screen"
    : > "$TMP/actions"
    {
        wait_screen "Status: Ready."
        printf '\e[C\r'
        wait_screen "Running: systemctl restart alpha"
        sleep 0.2
        printf '\x03'
        wait_screen "Status: Error: Interrupted."
        rm "$TMP/block"
        printf '\e[D\r'
        wait_screen "Confirmation [y/N]"
        sleep 0.2
        printf '\x03'
        wait_screen "Action cancelled"
        printf 'j'
        wait_screen "to return to service manager"
        sleep 0.2
        printf '\x03'
        wait_screen "Hint:" "$(( $(grep -aoF "Hint:" "$TMP/screen" | wc -l) + 1 ))"
        printf 'sa'
        wait_screen "Script Name:"
        sleep 0.2
        printf '\x03'
        wait_screen "Add script cancelled"
        printf 'q'
    } | run_app
    check "an interrupted action is logged" "1" "$(grep -c 'ACTION="restart".*RESULT="FAILURE"' "$LOG_FILE")"
    check "Ctrl+C in a confirmation cancels the action" "restart -- alpha" "$(cat "$TMP/actions")"
)

(
    begin
    : > "$TMP/screen"
    {
        wait_screen "Status: Ready."
        : > "$TMP/stty"    # From now on, the faked systemctl writes the terminal settings there
        printf 'r'
        wait_screen "metrics refreshed."
        printf '\e[C\r'
        wait_screen "'alpha' restarted."
        printf 'q'
    } | run_app
    check "Ctrl+Z is off in the list and during an action" "2" "$(grep -c 'susp = <undef>' "$TMP/stty")"
    rm "$TMP/stty"
)

(
    begin
    mkdir -p "$LOG_FILE"    # A folder in place of the file makes every write fail, even for root
    : > "$TMP/screen"
    {
        wait_screen "Status: "
        printf 'q'
    } | run_app
    check "a log that cannot be written is reported at the start" "1" "$(grep -acF "Status: Error: Cannot write the audit log" "$TMP/screen")"
)

(
    begin
    data__add_to_user_config alpha
    : > "$TMP/screen"
    {
        wait_screen "Status: Ready."
        printf 'q'
    } | LC_ALL=C run_app
    check "the layout is complete without a UTF-8 locale" "1" "$(grep -acF "── pinned ──────────────────────────── systemctl ──" "$TMP/screen")"
)

(
    begin
    : > "$TMP/screen"
    {
        wait_screen "Status: Ready."
        printf 'sa'
        wait_screen "Script Name: "
        sleep 0.2
        printf 'bc'
        sleep 0.2
        printf '\x01'    # Ctrl+A, like Home
        sleep 0.2
        printf 'a'
        wait_screen "abc"
        printf '\x03'
        wait_screen "Add script cancelled"
        printf 'q'
    } | run_app
    check "the prompt stays when the cursor moves to the start of the line" "0" "$(grep -acF $'\rabc' "$TMP/screen" || true)"
)

printf 'All checks passed.\n'
