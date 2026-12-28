# shellcheck shell=bash
# ==============================================================================
# UI FRAME BOX HELPERS (UTF-8 SAFE)
# ==============================================================================

# Print top rounded border of the TUI frame.
# Inputs: none
# Outputs: formatted border line on stdout
# Returns: 0
ui__print_box_top() {
    printf '%s%s%s%s%s\n' "$COLOR_BORDER" "$BOX_TL" "$HBAR" "$BOX_TR" "$COLOR_RESET"
}

# Print horizontal divider line inside the TUI frame.
# Inputs: none
# Outputs: formatted divider line on stdout
# Returns: 0
ui__print_box_divider() {
    printf '%s%s%s%s%s\n' "$COLOR_BORDER" "$BOX_ML" "$HBAR" "$BOX_MR" "$COLOR_RESET"
}

# Print bottom rounded border of the TUI frame.
# Inputs: none
# Outputs: formatted border line on stdout
# Returns: 0
ui__print_box_bottom() {
    printf '%s%s%s%s%s\n' "$COLOR_BORDER" "$BOX_BL" "$HBAR" "$BOX_BR" "$COLOR_RESET"
}

# Print a line that is already INNER_WIDTH characters wide, enclosed by vertical box borders.
# Inputs: $1=text, may contain ANSI colors
# Outputs: formatted frame row on stdout
# Returns: 0
ui__print_box_row() {
    printf '%s%s%s%s%s%s%s\n' "$COLOR_BORDER" "$BOX_V" "$COLOR_RESET" "$1" "$COLOR_BORDER" "$BOX_V" "$COLOR_RESET"
}

# Print a padded/truncated single-color line enclosed by vertical box borders.
# Inputs: $1=plain text, $2=ANSI color sequence (optional, defaults to COLOR_TEXT)
# Outputs: formatted frame row on stdout
# Returns: 0
ui__print_box_line() {
    local text="${1:0:$INNER_WIDTH}"
    local color="${2:-$COLOR_TEXT}"
    local spaces=""
    printf -v spaces '%*s' "$(( INNER_WIDTH - ${#text} ))" ""
    ui__print_box_row "${color}${text}${COLOR_RESET}${spaces}"
}

# Read one line typed by the user. Ctrl+C cancels only this prompt: reading runs in a
# subshell, which the signal ends.
# Inputs: $1=nameref to output string, $2...=options for read
# Outputs: sets referenced variable
# Returns: 0 on success, non-zero on Ctrl+C or end of input
ui__read_line() {
    local -n _url_out="$1"
    # read writes its prompt and the typed text to stderr, which the user may have sent to a file
    # shellcheck disable=SC2034
    { _url_out=$(read -r "${@:2}" line 2>&3 && printf '%s' "$line"); } 3>&1
}

# Render modal footer prompt and wait for user to press Enter.
# Inputs: $1=prompt text (optional)
# Outputs: modal footer on stdout
# Returns: 0
ui__wait_modal_footer() {
    local prompt="${1:-  Press [Enter] to return...}"

    ui__print_box_divider
    ui__print_box_line "$prompt" "$COLOR_HIGHLIGHT$COLOR_BOLD"
    ui__print_box_bottom
    # shellcheck disable=SC2034
    local ignored=""
    ui__read_line ignored || true
}
