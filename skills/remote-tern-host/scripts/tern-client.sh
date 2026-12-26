#!/usr/bin/env bash
# tern-client.sh - client-side helpers for Tern remote hosts (macOS, Linux, Windows Git Bash).
# Run on the machine whose Tern window should show the host. `help` lists the commands.
set -uo pipefail

PORT_DEFAULT=8376

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# timeout(1) is missing on stock macOS: fall back to gtimeout, else run without a limit.
tmo() {
  local s=$1; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$s" "$@"
  else "$@"; fi
}

os_name() {
  case "$(uname -s)" in
    Darwin) echo macos ;;
    Linux) echo linux ;;
    MINGW* | MSYS* | CYGWIN*) echo windows ;;
    *) echo unknown ;;
  esac
}
OS=$(os_name)

# Windows env paths (C:\Users\...) -> a path this shell can open.
to_posix() {
  if [ "$OS" = windows ] && command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi
}

find_tern() {
  if [ -n "${TERN_BIN:-}" ]; then printf '%s\n' "$TERN_BIN"; return 0; fi
  if command -v tern >/dev/null 2>&1; then command -v tern; return 0; fi
  local c
  for c in /Applications/Tern.app/Contents/MacOS/tern "$HOME/Applications/Tern.app/Contents/MacOS/tern" \
    "$HOME/.local/bin/tern" "$(to_posix "${LOCALAPPDATA:-/nonexistent}")/Programs/Tern/tern.exe"; do
    [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

TERN=$(find_tern) || TERN=""
need_tern() { [ -n "$TERN" ] || die "tern not found: install Tern (https://stencil.so/tern), open it once, or set TERN_BIN"; }

config_dir() {
  case "$OS" in
    windows) to_posix "${APPDATA:?APPDATA not set}/Tern" ;;
    macos) printf '%s' "$HOME/Library/Application Support/Tern" ;;
    *) printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/tern" ;;
  esac
}

is_endpoint_id() { [[ "$1" =~ ^01[0-9a-f]{64}$ ]]; }

# user@addr[:port] -> sets SPEC_USER SPEC_ADDR SPEC_PORT
parse_spec() {
  local s=$1
  SPEC_USER=""; SPEC_PORT=""
  if [[ "$s" == *@* ]]; then SPEC_USER=${s%%@*}; s=${s#*@}; fi
  if [[ "$s" =~ ^\[(.*)\]:([0-9]+)$ ]]; then SPEC_ADDR=${BASH_REMATCH[1]}; SPEC_PORT=${BASH_REMATCH[2]}
  elif [[ "$s" =~ ^([^:]+):([0-9]+)$ ]]; then SPEC_ADDR=${BASH_REMATCH[1]}; SPEC_PORT=${BASH_REMATCH[2]}
  else SPEC_ADDR=$s; fi
}

# Git Bash's own ssh-keygen can't load keys made by Windows OpenSSH ("error in libcrypto"); prefer Windows'.
KEYGEN=ssh-keygen
if [ "$OS" = windows ] && [ -x /c/Windows/System32/OpenSSH/ssh-keygen.exe ]; then KEYGEN=/c/Windows/System32/OpenSSH/ssh-keygen.exe; fi

backup() { [ -f "$1" ] && cp -p "$1" "$1.bak-remote-tern-$(date +%Y%m%d%H%M%S)"; }

ts_bin() {
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale; return 0; fi
  [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] && { echo /Applications/Tailscale.app/Contents/MacOS/Tailscale; return 0; }
  return 1
}

# ---------------------------------------------------------------- commands

cmd_preflight() {
  say "os=$OS"
  if [ -n "$TERN" ]; then
    say "tern=$TERN"
    say "tern_version=$("$TERN" --version 2>/dev/null | head -n1)"
  else
    say "tern=MISSING (install Tern from https://stencil.so/tern and open it once)"
  fi
  say "tern_config=$(config_dir)"
  if [ -n "$TERN" ]; then
    say "saved_hosts:"
    "$TERN" remote hosts 2>/dev/null | sed 's/^/  /'
    say "this_machine_serving:"
    tmo 30 "$TERN" remote doctor --host 2>&1 | grep -E '^(ok|FAIL|warn) +(mode|service|host key)' | cut -c1-160 | sed 's/^/  /'
  fi
  local ts
  if ts=$(ts_bin); then
    say "tailscale=$( "$ts" status --json 2>/dev/null | sed -n 's/.*"BackendState": *"\([^"]*\)".*/\1/p' | head -n1)"
    say "tailscale_ip=$("$ts" ip -4 2>/dev/null | head -n1)"
  else
    say "tailscale=not installed"
  fi
  if command -v ssh >/dev/null 2>&1; then say "ssh=$(command -v ssh)"; else say "ssh=MISSING"; fi
}

# Keys Tern offers when it logs in, from a doctor run against a dummy local address.
offered_fingerprints() {
  tmo 30 "$TERN" remote doctor 127.0.0.1:9 2>&1 | sed -n 's/^ok  *key  *[^ ]* \(SHA256:[^ ]*\).*/\1/p'
}

pub_fingerprint() { "$KEYGEN" -lf "$1" 2>/dev/null | awk '{print $2}'; }

cmd_device_key() {
  need_tern
  local generate=0
  [ "${1:-}" = "--generate" ] && generate=1
  local cfg; cfg=$(config_dir)
  if [ -s "$cfg/device.pub" ]; then
    cat "$cfg/device.pub"
    return 0
  fi
  command -v "$KEYGEN" >/dev/null 2>&1 || die "ssh-keygen not found (install OpenSSH)"
  local offered; offered=$(offered_fingerprints)
  local f pub fp tmp
  tmp=$(mktemp)
  for f in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ecdsa" "$HOME/.ssh/id_rsa"; do
    [ -f "$f" ] || continue
    if [ -f "$f.pub" ]; then pub=$(cat "$f.pub")
    else pub=$("$KEYGEN" -y -P '' -f "$f" 2>/dev/null | tr -d '\r') || continue
    fi
    printf '%s\n' "$pub" > "$tmp"
    fp=$(pub_fingerprint "$tmp")
    if [ -n "$fp" ] && printf '%s\n' "$offered" | grep -qxF "$fp"; then
      rm -f "$tmp"
      printf '%s\n' "$pub"
      return 0
    fi
  done
  rm -f "$tmp"
  if [ "$generate" = 1 ]; then
    [ -e "$HOME/.ssh/id_ed25519" ] && die "$HOME/.ssh/id_ed25519 exists but Tern does not offer it; check ~/.ssh/config IdentitiesOnly"
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    "$KEYGEN" -q -t ed25519 -N '' -C "tern@$(hostname)" -f "$HOME/.ssh/id_ed25519" || die "ssh-keygen failed"
    cat "$HOME/.ssh/id_ed25519.pub"
    return 0
  fi
  if printf '%s\n' "$offered" | grep -q .; then
    warn "Tern offers only its device key, which lives in the OS secret store."
    warn "Copy it from Tern: Add remote host... (Ctrl+Shift+Y / Cmd-Ctrl-N) shows 'This device' with Copy,"
    warn "or rerun with --generate to create ~/.ssh/id_ed25519, which Tern offers too."
    say "offered fingerprints:"; printf '%s\n' "$offered" | sed 's/^/  /'
  else
    warn "Tern offered no key; rerun with --generate to create ~/.ssh/id_ed25519"
  fi
  return 1
}

hosts_has() { "$TERN" remote hosts 2>/dev/null | awk -F'\t' '{print $1}' | grep -qxF "$1"; }

cmd_add_host() {
  need_tern
  [ $# -ge 1 ] || die "usage: add-host USER@ADDRESS [NAME] [--fingerprint SHA256:...]"
  local spec=$1; shift
  local name="" fp=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --fingerprint) fp=${2:-}; shift 2 ;;
      *) name=$1; shift ;;
    esac
  done
  parse_spec "$spec"
  [ -n "$SPEC_USER" ] || warn "no user@ given: Tern will log in as this machine's user name"
  if is_endpoint_id "$SPEC_ADDR"; then
    say "endpoint id: the address is the key, nothing to pin"
  elif [ -n "$fp" ]; then
    [[ "$fp" == SHA256:* ]] || die "fingerprint must look like SHA256:..."
    "$TERN" remote trust "$SPEC_ADDR:${SPEC_PORT:-$PORT_DEFAULT}" "$fp" || die "tern remote trust failed"
    say "pinned $SPEC_ADDR:${SPEC_PORT:-$PORT_DEFAULT} -> $fp"
  else
    warn "no --fingerprint: the first connection will stop on the host key; compare it with the host's 'info' output"
  fi
  local cfg; cfg=$(config_dir)
  local file="$cfg/hosts"
  if hosts_has "$spec"; then
    say "already in saved hosts: $spec"
  else
    mkdir -p "$cfg"
    if [ -s "$file" ] && [ -n "$(tail -c1 "$file")" ]; then printf '\n' >> "$file"; fi
    if [ -n "$name" ]; then printf '%s\t%s\n' "$spec" "$name" >> "$file"; else printf '%s\n' "$spec" >> "$file"; fi
    if hosts_has "$spec"; then
      say "saved to $file"
    else
      prune_file "$file" "$spec"
      warn "this Tern doesn't read $file; add the host once with Add remote host... (Ctrl+Shift+Y / Cmd-Ctrl-N) instead"
    fi
  fi
  "$TERN" remote hosts 2>/dev/null | sed 's/^/  /'
  say "testing..."
  cmd_test "$spec"
}

verdict() {
  local out=$1
  if grep -qE '^ok +auth' <<<"$out"; then echo "CONNECTED: logged in ($(sed -n 's/^ok  *auth  *//p' <<<"$out" | cut -c1-120))"; return 0; fi
  if grep -qE '^FAIL +linked' <<<"$out"; then echo "NOT-LINKED: the host's service has no relay link (asleep, service stopped, or relay link dropped): check the host, 'tern-host.sh restart', consider the watchdog or a Tailscale address"; return 1; fi
  if grep -qE '^warn +host key.*not pinned' <<<"$out"; then echo "UNTRUSTED: host key not pinned for this address: compare with the host's 'info' fingerprint, then add-host ... --fingerprint SHA256:..."; return 1; fi
  if grep -qE '^FAIL +udp' <<<"$out"; then echo "UNREACHABLE: UDP $PORT_DEFAULT does not answer at this address (offline, asleep, blocked, or service stopped)"; return 1; fi
  if grep -qiE '^FAIL +auth.*(permission|denied|refused)' <<<"$out"; then echo "DENIED: the host refused this device's keys: run device-key here and 'authorize' it on the host"; return 1; fi
  if grep -qE '^FAIL +auth' <<<"$out"; then echo "FAILED: $(sed -n 's/^FAIL  *auth  *//p' <<<"$out" | cut -c1-200)"; return 1; fi
  echo "UNKNOWN: read the doctor output above"; return 1
}

cmd_test() {
  need_tern
  [ $# -ge 1 ] || die "usage: test USER@ADDRESS [--watch N] [--interval SECONDS]"
  local spec=$1; shift
  local watch=0 interval=12
  while [ $# -gt 0 ]; do
    case "$1" in
      --watch) watch=${2:-10}; shift 2 ;;
      --interval) interval=${2:-12}; shift 2 ;;
      *) die "unknown option $1" ;;
    esac
  done
  if [ "$watch" -gt 0 ]; then
    local i out v fails=0
    for ((i = 1; i <= watch; i++)); do
      out=$(tmo 60 "$TERN" remote doctor "$spec" 2>&1)
      v=$(verdict "$out") || fails=$((fails + 1))
      say "$(date +%H:%M:%S) ${v%%:*}"
      [ "$i" -lt "$watch" ] && sleep "$interval"
    done
    say "watch: $((watch - fails))/$watch connected"
    [ "$fails" -eq 0 ]
    return
  fi
  local out
  out=$(tmo 60 "$TERN" remote doctor "$spec" 2>&1)
  printf '%s\n' "$out" | grep -vE '^warn +agent' | cut -c1-200
  say "---"
  verdict "$out"
}

# Remove matching lines from a file (backup first): field 1 equals or starts with ADDR (":port"/"]" forms) or the line contains FP.
prune_file() {
  local file=$1 addr=$2 fp=${3:-}
  [ -f "$file" ] || return 0
  local tmp; tmp=$(mktemp)
  awk -v a="$addr" -v fp="$fp" '
    { f=$1; drop=0
      if (f==a || index(f, a":")==1 || index(f, "["a"]")==1) drop=1
      if (fp!="" && index($0, fp)>0) drop=1
      if (drop) { n++ } else print }
    END { print n+0 > "/dev/stderr" }' "$file" > "$tmp" 2> "$tmp.count"
  local n; n=$(cat "$tmp.count"); rm -f "$tmp.count"
  if [ "${n:-0}" -gt 0 ]; then backup "$file"; cat "$tmp" > "$file"; say "removed $n line(s) from $file"; fi
  rm -f "$tmp"
}

cmd_forget() {
  need_tern
  [ $# -ge 1 ] || die "usage: forget USER@ADDRESS [SHA256:fingerprint]"
  local spec=$1 fp=${2:-}
  parse_spec "$spec"
  "$TERN" remote forget "$spec" 2>&1 | sed 's/^/  /'
  local cfg; cfg=$(config_dir)
  prune_file "$cfg/hosts" "$spec"
  prune_file "$cfg/known_hosts" "$SPEC_ADDR" "$fp"
  prune_file "$cfg/direct_addresses" "$SPEC_ADDR"
  say "saved hosts now:"
  "$TERN" remote hosts 2>/dev/null | sed 's/^/  /'
}

cmd_setup_ssh() {
  need_tern
  [ $# -ge 1 ] || die "usage: setup-ssh [USER@]HOST[:SSH-PORT]"
  local target=$1 out
  out=$("$TERN" remote setup "$target" 2>&1)
  printf '%s\n' "$out"
  local spec
  spec=$(sed -n 's/.*Added .* (\([^)]*\)) to your hosts.*/\1/p' <<<"$out" | tail -n1)
  [ -n "$spec" ] || die "setup did not report the added host"
  say "---"
  cmd_test "$spec"
}

cmd_ts_find() {
  local ts; ts=$(ts_bin) || die "tailscale not installed on this machine"
  [ $# -ge 1 ] || die "usage: ts-find NAME"
  local lines; lines=$("$ts" status 2>/dev/null | grep -iF -- "$1")
  [ -n "$lines" ] || die "no tailnet device matching '$1' (is the host signed in to the same tailnet?)"
  printf '%s\n' "$lines"
  local ip
  ip=$(printf '%s\n' "$lines" | grep -v 'offline' | head -n1 | awk '{print $1}')
  if [ -n "$ip" ]; then
    say "--- tailscale ping $ip"
    "$ts" ping -c 3 --timeout 5s "$ip" 2>&1 | tail -n 4
  else
    say "every match is offline"
  fi
}

usage() {
  cat <<'EOF'
tern-client.sh - client-side helpers for Tern remote hosts

  preflight                         this machine: tern, config folder, saved hosts, own service, tailscale, ssh
  device-key [--generate]           print the public key line to authorize on hosts
  add-host USER@ADDR [NAME] [--fingerprint SHA256:...]
                                    pin (non-endpoint addresses), save with a display name, test
  test USER@ADDR [--watch N] [--interval S]
                                    doctor + verdict, or N quick checks
  forget USER@ADDR [SHA256:...]     forget the host, its pin and direct address (backs up files)
  setup-ssh [USER@]HOST[:PORT]      tern remote setup over ssh, then test
  ts-find NAME                      find a tailnet device and ping it

ADDR is a hostname, IP, Tailscale IP, or a 66-hex endpoint id (01...).
Set TERN_BIN to use a specific tern binary.
EOF
}

main() {
  local cmd=${1:-help}
  [ $# -gt 0 ] && shift
  case "$cmd" in
    preflight) cmd_preflight "$@" ;;
    device-key) cmd_device_key "$@" ;;
    add-host) cmd_add_host "$@" ;;
    test) cmd_test "$@" ;;
    forget) cmd_forget "$@" ;;
    setup-ssh) cmd_setup_ssh "$@" ;;
    ts-find) cmd_ts_find "$@" ;;
    help | -h | --help) usage ;;
    *) usage; exit 2 ;;
  esac
}

main "$@"
