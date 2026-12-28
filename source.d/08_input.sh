# shellcheck shell=bash
# ==============================================================================
# KEYBOARD INPUT DECODING & RESIZE HANDLING
# ==============================================================================

_INPUT_RESIZED=0    # Set by the WINCH trap
readonly _INPUT_SEQ_TIMEOUT=0.2    # Longest pause inside one key sequence, a slow SSH line can split it

# Read and decode a single key or ANSI escape sequence into a nameref variable.
# Inputs: $1=nameref to output key string
# Outputs: sets referenced variable to decoded key token, or to RESIZE after a window resize
# Returns: 0 on success, 1 on EOF/read failure
input__read_key() {
    local -n _irk_out="$1"
    local _irk_k=""
    # Bash runs a WINCH trap only after read returns, so wake up regularly.
    # read returns more than 128 on a timeout, and 1 at end of input.
    local _irk_rc=1
    while (( _irk_rc != 0 )); do
        if (( _INPUT_RESIZED == 1 )); then
            _INPUT_RESIZED=0
            _irk_out="RESIZE"
            return 0
        fi
        _irk_rc=0
        IFS= read -rsn1 -t 0.5 _irk_k || _irk_rc=$?
        (( _irk_rc == 0 || _irk_rc > 128 )) || return 1
    done

    if [[ "$_irk_k" == $'\x1b' ]]; then
        local _irk_seq=""
        IFS= read -rsn1 -t "$_INPUT_SEQ_TIMEOUT" _irk_seq || true
        local _irk_alt=0
        if [[ "$_irk_seq" == $'\x1b' ]]; then    # Esc pressed twice, or Alt+Up sent as ESC ESC [ A
            _irk_alt=1
            _irk_seq=""
            IFS= read -rsn1 -t "$_INPUT_SEQ_TIMEOUT" _irk_seq || true
        fi
        if [[ -z "$_irk_seq" || "$_irk_seq" == $'\x1b' ]]; then
            _irk_out="ESC"
            return 0
        fi
        if [[ "$_irk_seq" == "[" ]]; then
            # Read up to the final byte, so the rest of an unknown sequence
            # (e.g. Ctrl+Up = ESC[1;5A) is not taken as typed letters.
            local _irk_code="" _irk_ch=""
            while IFS= read -rsn1 -t "$_INPUT_SEQ_TIMEOUT" _irk_ch; do
                _irk_code+="$_irk_ch"
                [[ "$_irk_ch" == [[:alpha:]~@^] ]] && break
            done
            case "$_irk_code" in
                A) _irk_out="UP" ;;
                B) _irk_out="DOWN" ;;
                C) _irk_out="RIGHT" ;;
                D) _irk_out="LEFT" ;;
                H|1~|7~) _irk_out="HOME" ;;
                F|4~|8~) _irk_out="END" ;;
                *) _irk_out="IGNORE" ;;
            esac
            (( _irk_alt == 0 )) || _irk_out="IGNORE"
            return 0
        elif [[ "$_irk_seq" == "O" ]]; then
            local _irk_code=""
            IFS= read -rsn1 -t "$_INPUT_SEQ_TIMEOUT" _irk_code || true
            case "$_irk_code" in
                A) _irk_out="UP" ;;
                B) _irk_out="DOWN" ;;
                C) _irk_out="RIGHT" ;;
                D) _irk_out="LEFT" ;;
                H) _irk_out="HOME" ;;
                F) _irk_out="END" ;;
                *) _irk_out="IGNORE" ;;
            esac
            (( _irk_alt == 0 )) || _irk_out="IGNORE"
            return 0
        fi
        _irk_out="IGNORE"    # Alt+letter
        return 0
    elif [[ -z "$_irk_k" || "$_irk_k" == $'\n' || "$_irk_k" == $'\r' ]]; then
        _irk_out="ENTER"
        return 0
    elif [[ "$_irk_k" == $'\t' ]]; then
        _irk_out="TAB"
        return 0
    elif [[ "$_irk_k" == $'\x7f' || "$_irk_k" == $'\x08' ]]; then
        _irk_out="BACKSPACE"
        return 0
    else
        _irk_out="$_irk_k"
        return 0
    fi
}
