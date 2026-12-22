#!/usr/bin/env bash
# setup/setup.sh: make a Linux box ready for a coding assistant that keeps running when your laptop is
# closed and that you can pick up on your phone. Run it ON THE BOX, as yourself (never with sudo).
#
#   ./setup.sh install --assistant claude|codex|antigravity [--project DIR] [--name NAME] [--phone|--no-phone] [--dry-run]
#   ./setup.sh check      say PASS, FAIL or WAIT for each step, with what to do; changes nothing
#   ./setup.sh off        stop the phone service and remove it; the assistant, its sign-in and your files stay
#   ./setup.sh steps      print the steps as the table in FOR_AGENTS.md
#
# Safe to run again: a step that is already in place is left alone. Everything goes into your own home.
# Exit code: 0 every step passes, 1 a step failed, 2 wrong usage, 3 waiting for a person (sign in, trust the folder).
set -uo pipefail   # so never `... | grep -q`: it stops reading early, and the pipe then counts as failed

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${HOME:?HOME is not set}"
CONF_DIR="$HOME/.config/devbox-kit"
CONF="$CONF_DIR/setup.conf"                       # the choices of the last install, read by every later command
LOG_DIR="$HOME/.local/state/devbox-kit"           # each phone service's own words since its last start
# Where systemd reads your services: it goes by its own environment, not by this shell's.
UNIT_DIR="$(systemctl --user show-environment 2>/dev/null | sed -n 's/^XDG_CONFIG_HOME=//p')"
UNIT_DIR="${UNIT_DIR:-$HOME/.config}/systemd/user"
BIN_DIR="$HOME/.local/bin"
START_WAIT_S="${DEVBOX_SETUP_WAIT_S:-40}"         # how long a phone service may take to come up

# shpool's own release files. To move to a newer one: change the version and both checksums together.
SHPOOL_VERSION=0.11.8
shpool_sha256() { # <machine type, as uname -m prints it>
    case "$1" in
        aarch64) echo cd4af68eedd55666895c10316cf62bfd3a7eb6adc3b0c08d3030dbab65340372 ;;
        x86_64) echo 70cd4fd57c11d8ac9a86ae7629771768c820a6e41a59a39fc99169f77eeba16b ;;
        *) return 1 ;;
    esac
}

FIRST_START_HINT="answer yes twice, and press Ctrl-C when it says it is connected"
EXIT_FAIL=1 EXIT_USAGE=2 EXIT_PERSON=3
ASSISTANTS="claude codex antigravity"
ASSISTANT="" PROJECT="" NAME="" PHONE="" DRY_RUN=no SAVED_ASSISTANT=""

usage() { [ -z "${1:-}" ] || echo "[ERROR] $1" >&2; sed -n '5,8p' "${BASH_SOURCE[0]}" | sed 's/^#   //' >&2; exit "$EXIT_USAGE"; }
info() { printf '      %s\n' "$*"; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit "$EXIT_FAIL"; }

# ---- the steps: id | what it gives | how it is checked | what to do when it fails --------------------
steps() {
    cat <<'S'
machine|A Linux box with a systemd user manager, `curl`, `tar` and `sha256sum`|`systemctl --user show-environment` answers|Log in with ssh as yourself, not through `su` or `sudo`; install the named tool
session|Terminal sessions that outlive the connection (shpool)|Its user service runs and `shpool list` answers|`journalctl --user -u shpool -n 20`
linger|Your services keep running after you log out and start again after a reboot|`loginctl show-user` says `Linger=yes`|Ask an administrator to run `sudo loginctl enable-linger <you>`
assistant|The assistant's own command line tool, from its maker's installer|The tool prints its version|Run the installer the message names and read its output
signin|The assistant is signed in with your own account|The tool's own sign-in status|A person signs in: run the command the message prints, open the link it shows
phone|The assistant can be reached from your phone, also after a reboot|Its service runs and says it is connected (Codex: that it started)|Read the reason printed; at the first start a person answers two questions in a terminal
S
}

steps_table() {
    # shellcheck disable=SC2016  # the backticks are Markdown
    printf '| Step | What it gives | How it is checked | If it fails |\n|---|---|---|---|\n'
    # shellcheck disable=SC2016
    steps | while IFS='|' read -r id what how fix; do printf '| `%s` | %s | %s | %s |\n' "$id" "$what" "$how" "$fix"; done
}

# ---- one set of functions per assistant: <name>_tool, _installer, _signed_in, _login, _phone_on, ... --
# Facts from each maker's documentation, read 2026-12-22:
#   Claude: code.claude.com/docs/en/remote-control. `claude remote-control` stays in the foreground and ends by
#     itself after about 10 minutes without a network. At its first start it asks two questions, whether you trust
#     the folder and whether to enable Remote Control, and only a terminal can answer them (2.1.355).
#   Antigravity: antigravity.google/docs/remote-control. `agy remote-control start` registers its own service.
#   Codex: developers.openai.com/codex/cli/reference. `codex remote-control start` starts a background server.
# The sign-in command as it can be typed now: right after an install the tool is not on the PATH yet.
login_command() {
    local login tool
    login="$("${ASSISTANT}_login")"; tool="$("${ASSISTANT}_tool")"
    if command -v "${login%% *}" >/dev/null 2>&1; then echo "$login"; else echo "$tool ${login#* }"; fi
}
find_tool() { command -v "$1" 2>/dev/null || { [ -x "$BIN_DIR/$1" ] && printf '%s\n' "$BIN_DIR/$1"; }; }

claude_tool() { find_tool claude; }
claude_installer() { echo "https://claude.ai/install.sh bash"; }
claude_arguments() { echo "remote-control --name $NAME"; }
claude_signed_in() { "$(claude_tool)" auth status >/dev/null 2>&1; }
claude_login() { echo "claude auth login"; }
claude_unit() { echo devbox-phone-claude.service; }
claude_service() { printf 'Restart=always\nRestartSec=30\n'; }
claude_phone_on() { write_unit "$(claude_unit)"; }
claude_phone_off() { remove_unit "$(claude_unit)"; }
claude_current() { unit_is_current "$(claude_unit)"; }
claude_connected() { [[ "$(phone_log)" == *Connected* ]]; }
claude_says() { echo "connected"; }
claude_first_start() { echo "remote-control --name $NAME"; }
claude_phone_where() { echo "the Claude app, or claude.ai/code: look for \"$NAME\""; }

codex_tool() { find_tool codex; }
codex_installer() { echo "https://chatgpt.com/codex/install.sh sh"; }
codex_signed_in() { "$(codex_tool)" login status >/dev/null 2>&1; }
codex_login() { echo "codex login --device-auth"; }
codex_unit() { echo devbox-phone-codex.service; }
codex_arguments() { echo "remote-control start"; }
codex_service() { printf 'Type=oneshot\nRemainAfterExit=yes\nExecStop=%s remote-control stop\n' "$(codex_tool)"; }
codex_phone_on() { write_unit "$(codex_unit)"; }
codex_phone_off() { remove_unit "$(codex_unit)"; }
codex_current() { unit_is_current "$(codex_unit)"; }
# `start` reports success and leaves its server behind: the server must still be there.
codex_connected() { local n; n="$(systemctl --user show "$(codex_unit)" -p TasksCurrent --value)"; [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 0 ]; }
codex_says() { echo "started; experimental, and the phone link is not tested by us"; }
codex_phone_where() { echo "the ChatGPT app, after pairing: run '$(codex_tool) remote-control pair' and enter the code it prints (experimental)"; }

antigravity_tool() { find_tool agy; }
antigravity_installer() { echo "https://antigravity.google/cli/install.sh bash"; }
antigravity_signed_in() { "$(antigravity_tool)" login --status >/dev/null 2>&1; }
antigravity_login() { echo "agy login --no-browser"; }
antigravity_unit() { echo antigravity-cli-daemon.service; }   # the name agy itself registers
antigravity_phone_on() { (cd "$PROJECT" && "$(antigravity_tool)" remote-control start --name "$NAME"); }
antigravity_status() { "$(antigravity_tool)" remote-control status 2>/dev/null; }
antigravity_connected() { [[ "$(antigravity_status)" == *"Daemon status: active"* ]]; }
antigravity_current() { [[ "$(antigravity_status)" == *"Instance name: $NAME "* ]]; }
antigravity_says() { echo "connected"; }
antigravity_phone_off() { "$(antigravity_tool)" remote-control stop; }
antigravity_phone_where() { echo "the Antigravity app, or antigravity.google.com: look for \"$NAME\""; }

# ---- the phone service we write ourselves ------------------------------------------------------------
# A login shell of bash, so that the assistant sees the PATH and variables of your ~/.profile. The log is emptied at
# every start, so it speaks of the running service only, and it needs no right to read the system's journal.
unit_text() {
    cat <<U
[Unit]
Description=devbox-kit: $ASSISTANT, reachable from your phone
StartLimitIntervalSec=0

[Service]
WorkingDirectory=$PROJECT
ExecStart=/bin/bash -lc 'umask 077; exec $("${ASSISTANT}_tool") $("${ASSISTANT}_arguments") >$LOG_DIR/phone-$ASSISTANT.log 2>&1'
$("${ASSISTANT}_service")

[Install]
WantedBy=default.target
U
}
unit_is_current() { [ "$(cat "$UNIT_DIR/$1" 2>/dev/null)" = "$(unit_text)" ]; }
write_unit() {
    mkdir -p "$UNIT_DIR" "$LOG_DIR"
    unit_text > "$UNIT_DIR/$1" || die "could not write $UNIT_DIR/$1"
    systemctl --user daemon-reload && systemctl --user enable "$1" >/dev/null 2>&1 && systemctl --user restart "$1"
}
remove_unit() {
    local unit="$1"
    systemctl --user disable --now "$unit" >/dev/null 2>&1
    ! is_active "$unit" || return 1   # never remove the file of a service that still runs
    rm -f "${UNIT_DIR:?}/${unit:?}"
    systemctl --user daemon-reload
}
is_active() { [ "$(systemctl --user is-active "$1" 2>/dev/null)" = active ]; }
phone_log() { cat "$LOG_DIR/phone-$ASSISTANT.log" 2>/dev/null; }

# ---- checks: each prints one line and returns 0 (PASS), 1 (FAIL) or 3 (WAIT, a person has to act) ----
report() { printf '%-5s %-10s %s\n' "$1" "$2" "$3"; }
pass() { report PASS "$@"; }
fail() { report FAIL "$@"; return "$EXIT_FAIL"; }
wait_for_person() { report WAIT "$@"; return "$EXIT_PERSON"; }

check_machine() {
    local tool
    [ "$(uname -s)" = Linux ] || { fail machine "this is $(uname -s); the box must run Linux"; return; }
    for tool in curl tar sha256sum systemctl loginctl; do
        command -v "$tool" >/dev/null || { fail machine "'$tool' is missing; the box needs curl, tar, coreutils and systemd"; return; }
    done
    systemctl --user show-environment >/dev/null 2>&1 \
        || { fail machine "no systemd user manager here; log in with ssh as yourself, not through su or sudo"; return; }
    pass machine "$(uname -m), systemd user manager answers"
}

shpool_cmd() { find_tool shpool || { [ -x "$HOME/.cargo/bin/shpool" ] && printf '%s\n' "$HOME/.cargo/bin/shpool"; }; }

check_session() {
    local shpool
    shpool="$(shpool_cmd)" || { fail session "shpool is not installed; run: $0 install"; return; }
    # The service first: `shpool list` starts a server of its own when none runs, and that one dies with the login.
    is_active shpool.socket || is_active shpool.service || { fail session "shpool does not run as a service; run: $0 install"; return; }
    "$shpool" list >/dev/null 2>&1 || { fail session "shpool does not answer; see: journalctl --user -u shpool -n 20"; return; }
    pass session "shpool answers"
}

check_linger() {
    [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null)" = yes ] \
        || { fail linger "your services stop when you log out; ask an administrator to run: sudo loginctl enable-linger $(id -un)"; return; }
    pass linger "services keep running after you log out"
}

check_assistant() {
    local tool version url
    url="$("${ASSISTANT}_installer")"
    tool="$("${ASSISTANT}_tool")" || { fail assistant "$ASSISTANT is not installed; its maker's installer is ${url%% *} (its output is above, after an install)"; return; }
    version="$("$tool" --version 2>/dev/null | head -n 1)"
    [ -n "$version" ] || { fail assistant "$tool prints no version; run it by hand to see why"; return; }
    pass assistant "$tool, version $version"
}

check_signin() {
    "${ASSISTANT}_tool" >/dev/null || { fail signin "$ASSISTANT is not installed yet"; return; }
    "${ASSISTANT}_signed_in" || { wait_for_person signin "sign in with your own account: $(login_command)   (then run $0 install again)"; return; }
    pass signin "signed in"
}

check_phone() {
    local unit log
    unit="$("${ASSISTANT}_unit")"
    if [ "$PHONE" = no ]; then
        ! is_active "$unit" || { fail phone "switched off by choice, but $unit still runs; run: $0 off"; return; }
        pass phone "switched off by choice; to turn it on: $0 install --phone"; return
    fi
    if is_active "$unit"; then
        "${ASSISTANT}_connected" || { fail phone "$unit runs but is not connected yet; try again in a minute. Its log: $(log_place)"; return; }
        "${ASSISTANT}_current" || { fail phone "it runs with an earlier name or folder; run: $0 install"; return; }
        pass phone "$("${ASSISTANT}_says"); open $("${ASSISTANT}_phone_where")"; return
    fi
    quiet_check signin || { wait_for_person phone "comes after the sign-in"; return; }
    log="$(phone_log | grep -v '^\s*$' | tail -n 15)"
    case "$log" in
        *"not trusted"*|*"Enable Remote Control?"*)
            wait_for_person phone "answer its two first questions in a terminal: cd $PROJECT && $(claude_tool) $(claude_first_start)   ($FIRST_START_HINT, then run $0 install again)"
            return ;;
        *"must be logged in"*) wait_for_person phone "sign in again: $(login_command)"; return ;;
    esac
    fail phone "$unit does not run; its last words: $(printf '%s' "${log:-none}" | tail -n 1)   Its log: $(log_place)"
}
log_place() { if [ "$ASSISTANT" = antigravity ]; then echo "journalctl --user -u $(antigravity_unit) -n 20"; else echo "$LOG_DIR/phone-$ASSISTANT.log"; fi; }

check_all() {
    local worst=0 rc id
    for id in machine session linger assistant signin phone; do
        "check_$id"; rc=$?
        [ "$rc" -eq 0 ] && continue
        [ "$worst" -eq "$EXIT_FAIL" ] || worst=$rc
        [ "$id" != machine ] || break
    done
    return "$worst"
}

# ---- install: put each step in place, unless its check already passes ---------------------------------
would() { [ "$DRY_RUN" = yes ] && printf 'WOULD %-10s %s\n' "$1" "$2"; }
quiet_check() { "check_$1" >/dev/null 2>&1; }

fetch() { curl -fsSL --retry 2 --connect-timeout 15 -o "$2" "$1" || die "could not download $1"; }

install_session() {
    quiet_check session && return
    local shpool
    if [ -e "$UNIT_DIR/shpool.service" ] || [ -e "$UNIT_DIR/shpool.socket" ]; then
        info "shpool has a service of its own already, which does not run: it is left as it is"; return
    fi
    would session "$(shpool_cmd >/dev/null || echo "install shpool $SHPOOL_VERSION into $BIN_DIR and ")run shpool as a user service" && return
    shpool_cmd >/dev/null || download_shpool
    shpool="$(shpool_cmd)"
    mkdir -p "$UNIT_DIR"
    sed "s|%h/.local/bin/shpool|$shpool|" "$HERE/shpool.service" > "$UNIT_DIR/shpool.service"
    cp "$HERE/shpool.socket" "$UNIT_DIR/"
    systemctl --user daemon-reload && systemctl --user enable --now shpool.socket shpool.service >/dev/null 2>&1
}

download_shpool() {
    local arch want tmp
    arch="$(uname -m)"
    want="$(shpool_sha256 "$arch")" || die "no ready-made shpool for $arch; install it with cargo, as in session/README.md, then run this again"
    tmp="$(mktemp -d)" || die "could not create a temporary folder"
    fetch "https://github.com/shell-pool/shpool/releases/download/v$SHPOOL_VERSION/shpool-$arch-unknown-linux-musl.tar.gz" "$tmp/shpool.tgz"
    echo "$want  $tmp/shpool.tgz" | sha256sum -c --quiet || die "shpool's download does not match its checksum; nothing was installed"
    # shellcheck disable=SC2015  # any failure on this line ends the script
    tar -xzf "$tmp/shpool.tgz" -C "$tmp" shpool && mkdir -p "$BIN_DIR" && install -m 755 "$tmp/shpool" "$BIN_DIR/shpool" \
        || die "could not install shpool into $BIN_DIR"
    rm -f "${tmp:?}/shpool" "${tmp:?}/shpool.tgz" && rmdir "$tmp"
}

install_linger() {
    quiet_check linger && return
    would linger "loginctl enable-linger" && return
    loginctl enable-linger >/dev/null 2>&1   # refused on some machines: the check says who has to do it
}

install_assistant() {
    "${ASSISTANT}_tool" >/dev/null && return
    local url shell script
    read -r url shell <<<"$("${ASSISTANT}_installer")"
    would assistant "run the maker's installer: $url" && return
    script="$(mktemp)" || die "could not create a temporary file"
    fetch "$url" "$script"   # whole file first: a download cut short must not run half an installer
    info "running $ASSISTANT's own installer ($url)"
    # Codex's installer would ask to start Codex at once, and it asks the terminal, not its input.
    CODEX_NON_INTERACTIVE=1 "$shell" "$script" </dev/null 2>&1 | sed 's/^/      | /'
    rm -f "${script:?}"
}

install_signin() {
    quiet_check signin && return
    would signin "a person signs in: $("${ASSISTANT}_login")" && return
    [ -t 0 ] && [ -t 1 ] || return   # no terminal: the check prints the command and the script exits 3
    "${ASSISTANT}_tool" >/dev/null || return
    info "sign in with your own account: open the link below on any device"
    local login
    read -r -a login <<<"$("${ASSISTANT}_login")"
    "$("${ASSISTANT}_tool")" "${login[@]:1}"
}

wait_for_service() { # until it has been up and connected for 10 s in a row, has failed, or START_WAIT_S is gone
    local unit steady=0 waited=0
    unit="$("${ASSISTANT}_unit")"
    while [ "$waited" -lt "$START_WAIT_S" ] && [ "$steady" -lt 10 ]; do
        sleep 1; waited=$((waited + 1))
        if is_active "$unit" && "${ASSISTANT}_connected"; then steady=$((steady + 1)); else steady=0; fi
        [ "$(systemctl --user show "$unit" -p SubState --value)" = auto-restart ] && return
    done
}

install_phone() {
    # Phone access follows the choice, whatever ran before: off means off, and another assistant hands over.
    if [ -n "$SAVED_ASSISTANT" ] && [ "$SAVED_ASSISTANT" != "$ASSISTANT" ] && is_active "$("${SAVED_ASSISTANT}_unit")"; then
        would phone "switch off phone access to $SAVED_ASSISTANT" || "${SAVED_ASSISTANT}_phone_off" || info "phone access to $SAVED_ASSISTANT could not be switched off"
    fi
    if [ "$PHONE" = no ]; then
        is_active "$("${ASSISTANT}_unit")" || return
        would phone "switch off phone access" || "${ASSISTANT}_phone_off"
        return
    fi
    quiet_check phone && return
    would phone "keep $ASSISTANT reachable from your phone, in $PROJECT, as \"$NAME\"" && return
    quiet_check signin || return   # nothing to start before the sign-in
    "${ASSISTANT}_phone_on"
    wait_for_service
    if [ -t 0 ] && [ -t 1 ] && [[ "$(check_phone)" == *"two first questions"* ]]; then   # not a pipe: WAIT is a non-zero status
        systemctl --user stop "$("${ASSISTANT}_unit")"
        info "$ASSISTANT starts here once: $FIRST_START_HINT"
        local first
        read -r -a first <<<"$("${ASSISTANT}_first_start")"
        trap : INT   # the Ctrl-C is meant for the assistant, not for this script
        (cd "$PROJECT" && "$("${ASSISTANT}_tool")" "${first[@]}")
        trap - INT
        "${ASSISTANT}_phone_on"
        wait_for_service
    fi
}

cmd_install() {
    local id
    if [ -z "$ASSISTANT" ]; then
        [ -t 0 ] || usage "say which assistant: --assistant claude, codex or antigravity"
        PS3="Which assistant do you have an account with? "
        # shellcheck disable=SC2086  # a list of words on purpose
        select ASSISTANT in $ASSISTANTS; do [ -n "$ASSISTANT" ] && break; done
        [ -n "$ASSISTANT" ] || exit "$EXIT_USAGE"
    fi
    [ -z "${SUDO_USER:-}" ] || [ "$(id -u)" -ne 0 ] || die "run this as yourself, without sudo: everything goes into your own home"
    quiet_check machine || { check_machine; exit "$EXIT_FAIL"; }
    if [ "$DRY_RUN" = no ]; then
        mkdir -p "$PROJECT" "$CONF_DIR" || die "could not create $PROJECT"
        choices > "$CONF"
    fi
    for id in session linger assistant signin phone; do "install_$id"; done
    [ "$DRY_RUN" = no ] || { echo "Nothing was changed."; exit 0; }
    echo; check_all
}

choices() { printf 'ASSISTANT=%s\nPROJECT=%s\nNAME=%s\nPHONE=%s\n' "$ASSISTANT" "$PROJECT" "$NAME" "$PHONE"; }

cmd_off() {
    quiet_check machine || { check_machine; exit "$EXIT_FAIL"; }
    "${ASSISTANT}_phone_off" || true
    if is_active "$("${ASSISTANT}_unit")"; then fail phone "$("${ASSISTANT}_unit") still runs; see: systemctl --user status $("${ASSISTANT}_unit")"; exit; fi
    PHONE=no
    mkdir -p "$CONF_DIR" && choices > "$CONF"
    echo "The phone service of $ASSISTANT is off. To turn it on again: $0 install --phone"
}

load_choices() { # what install saved, unless the command line says otherwise; read as data, never run
    local key value
    [ -f "$CONF" ] || return 0
    while IFS='=' read -r key value; do
        case "$key" in
            ASSISTANT) SAVED_ASSISTANT="$value"; ASSISTANT="${ASSISTANT:-$value}" ;;
            PROJECT) PROJECT="${PROJECT:-$value}" ;;
            NAME) NAME="${NAME:-$value}" ;;
            PHONE) PHONE="${PHONE:-$value}" ;;
        esac
    done < "$CONF"
}

is_assistant() { case "$1" in claude|codex|antigravity) ;; *) return 1 ;; esac; }

COMMAND="${1:-}"; [ $# -eq 0 ] || shift
case "$COMMAND" in
    install|check|off) ;;
    steps) steps_table; exit 0 ;;
    -h|--help|help) usage 2>&1 | cat; exit 0 ;;
    "") usage ;;
    *) usage "unknown command: $COMMAND" ;;
esac
while [ $# -gt 0 ]; do
    case "$1" in
        --assistant|--project|--name) [ $# -ge 2 ] || usage "$1 needs a value"
            case "$1" in --assistant) ASSISTANT="$2" ;; --project) PROJECT="$2" ;; --name) NAME="$2" ;; esac; shift 2 ;;
        --phone) PHONE=yes; shift ;;
        --no-phone) PHONE=no; shift ;;
        --dry-run) [ "$COMMAND" = install ] || usage "--dry-run goes with install only"; DRY_RUN=yes; shift ;;
        *) usage "unknown option: $1" ;;
    esac
done
load_choices
PROJECT="${PROJECT:-$HOME/projects/first}"; NAME="${NAME:-$(uname -n)}"; PHONE="${PHONE:-yes}"
is_assistant "${ASSISTANT:-claude}" || usage "unknown assistant: $ASSISTANT (choose from: $ASSISTANTS)"
is_assistant "${SAVED_ASSISTANT:-claude}" || SAVED_ASSISTANT=""
# Both end up inside a service file, so they are checked rather than quoted.
[[ "$PROJECT" =~ ^/[A-Za-z0-9._/@+-]+$ ]] || usage "--project must be a full path of letters, digits and . _ @ + - only: $PROJECT"
[[ "$NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || usage "--name may hold letters, digits and . _ - only: $NAME"
[ "${PROJECT%/}" != "${HOME%/}" ] || usage "--project cannot be your home folder: Claude never remembers trust for it. Name a folder inside it"
[ "$COMMAND" = install ] || [ -n "$ASSISTANT" ] || die "nothing is set up here yet; run: $0 install"

case "$COMMAND" in
    install) cmd_install ;;
    check) check_all ;;
    off) cmd_off ;;
esac
