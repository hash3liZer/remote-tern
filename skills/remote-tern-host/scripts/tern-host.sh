#!/bin/sh
# tern-host.sh - prepare and look after a Tern remote host (macOS or Linux).
# Run it ON the machine other computers should reach:
#   sh tern-host.sh info
#   curl -fsSL "$REMOTE_TERN_RAW/tern-host.sh" -o ~/tern-host.sh && sh ~/tern-host.sh info
# `sh tern-host.sh help` lists the commands. Nothing here needs root except
# `keep-awake permanent|restore` on macOS, which runs sudo (typed at the host).
set -u

REMOTE_TERN_RAW=${REMOTE_TERN_RAW:-https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts}
LABEL=so.stencil.tern.remote
WATCHDOG_LABEL=io.github.remote-tern.watchdog
OS=$(uname -s)
DATA_DIR="$HOME/.remote-tern"
AUTH_KEYS="$HOME/.ssh/authorized_keys"

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

find_tern() {
  if [ -n "${TERN_BIN:-}" ] && [ -x "${TERN_BIN}" ]; then say "$TERN_BIN"; return 0; fi
  if command -v tern >/dev/null 2>&1; then command -v tern; return 0; fi
  for c in /Applications/Tern.app/Contents/MacOS/tern "$HOME/Applications/Tern.app/Contents/MacOS/tern" \
    "$HOME/.local/bin/tern" "$HOME/.local/share/tern/build/tern"; do
    [ -x "$c" ] && { say "$c"; return 0; }
  done
  return 1
}

tern_missing() {
  case "$OS" in
    Darwin) say "Tern is not installed here. Install the Tern app (https://stencil.so/tern), open it once, then rerun." ;;
    *) say "Tern is not installed here. From a computer that can SSH to this one, run: tern remote setup $(id -un)@$(hostname)" ;;
  esac
}

ts_bin() {
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale; return 0; fi
  [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] && { say /Applications/Tailscale.app/Contents/MacOS/Tailscale; return 0; }
  return 1
}

json_field() { sed -n "s/.*\"$1\": *\"\\([^\"]*\\)\".*/\\1/p" | head -n 1; }

service_pid() {
  pid=""
  case "$OS" in
    Darwin) pid=$(launchctl list 2>/dev/null | awk -v l="$LABEL" '$3==l && $1!="-" {print $1; exit}') ;;
    *) pid=$(systemctl --user show -p MainPID --value tern-remote 2>/dev/null | awk '$1>0 {print $1}') ;;
  esac
  [ -n "$pid" ] || pid=$(pgrep -u "$(id -u)" -f 'tern remote serve' 2>/dev/null | head -n 1)
  say "$pid"
}

# Established TCP connections to port 443 held by the service (its relay link).
relay_conns() {
  case "$OS" in
    Darwin) lsof -nP -a -p "$1" -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk 'NR>1 && $9 ~ /:443$/' | wc -l ;;
    *) ss -tnpH state established 2>/dev/null | grep "pid=$1," | awk '$4 ~ /:443$/' | wc -l ;;
  esac | tr -d ' '
}

log_file() {
  case "$OS" in
    Darwin) say "$HOME/Library/Logs/tern-remote.log" ;;
    *) say "" ;;
  esac
}

show_logs() {
  n=${1:-40}
  case "$OS" in
    Darwin) f=$(log_file); [ -f "$f" ] && tail -n "$n" "$f" || say "no log at $f" ;;
    *) journalctl --user -u tern-remote -n "$n" --no-pager -o cat 2>/dev/null || say "no journal for tern-remote" ;;
  esac
}

mac_system_plist_warn() {
  [ "$OS" = Darwin ] || return 0
  if [ -f /Library/LaunchDaemons/so.stencil.tern.remote.plist ]; then
    warn "an old system service is installed (/Library/LaunchDaemons/so.stencil.tern.remote.plist)."
    warn "If it loads at boot it takes UDP 8376 and your per-user service can't. Set it aside with:"
    warn "  sudo mv /Library/LaunchDaemons/so.stencil.tern.remote.plist ~/so.stencil.tern.remote.system.plist.bak"
  fi
}

# ---------------------------------------------------------------- info / status

cmd_info() {
  T=$(find_tern) || { tern_missing; say "REMOTE-TERN-HOST user=$(id -un) host=$(hostname) tern=missing"; return 1; }
  ver=$("$T" --version 2>/dev/null | head -n 1)
  key=$("$T" remote host-key --user 2>/dev/null)
  eid=$(printf '%s' "$key" | json_field endpoint_id)
  fp=$(printf '%s' "$key" | json_field fingerprint)
  pid=$(service_pid)
  if [ -n "$pid" ]; then svc="running(pid $pid)"; rc=$(relay_conns "$pid"); [ "${rc:-0}" -gt 0 ] && relay=linked || relay=down
  else svc=stopped; relay=down; fi
  tsip=""; ts=$(ts_bin) && tsip=$("$ts" ip -4 2>/dev/null | head -n 1)
  nkeys=0; [ -f "$AUTH_KEYS" ] && nkeys=$(grep -c '^[^#]' "$AUTH_KEYS" 2>/dev/null)
  say "user          $(id -un)"
  say "hostname      $(hostname)"
  say "os            $OS $(uname -m)"
  say "tern          $T ($ver)"
  say "service       $svc"
  say "relay link    $relay"
  say "endpoint id   ${eid:-unknown}"
  say "fingerprint   ${fp:-unknown}"
  say "tailscale ip  ${tsip:-none}"
  say "authorized    $nkeys key(s) in $AUTH_KEYS"
  if [ -f "$AUTH_KEYS" ]; then awk '/^[^#]/ {print "  - " $1 " ... " $NF}' "$AUTH_KEYS"; fi
  mac_system_plist_warn
  [ "$svc" = stopped ] && say "next: sh tern-host.sh install   (and turn on Tern > Settings > Hosts > Sharing > Share sessions)"
  say "REMOTE-TERN-HOST user=$(id -un) endpoint_id=${eid:-?} fingerprint=${fp:-?} tailscale_ip=${tsip:-none} service=${svc%%(*} relay=$relay"
}

cmd_status() {
  cmd_info
  say "--- recent service log"
  show_logs 15 | cut -c1-160
}

# ---------------------------------------------------------------- install / service

enable_linger() {
  [ "$OS" = Linux ] || return 0
  command -v loginctl >/dev/null 2>&1 || return 0
  if loginctl show-user "$(id -un)" -p Linger 2>/dev/null | grep -q 'Linger=yes'; then return 0; fi
  if loginctl enable-linger "$(id -un)" 2>/dev/null; then say "enabled linger: the service survives logout and starts at boot"
  else warn "could not enable linger; to keep the service after logout/reboot run: sudo loginctl enable-linger $(id -un)"; fi
}

cmd_install() {
  T=$(find_tern) || { tern_missing; exit 1; }
  if [ "${1:-}" = "--at-boot" ]; then
    "$T" remote install --user --at-boot || { warn "--at-boot not supported by this Tern; installing without it"; "$T" remote install --user || die "tern remote install --user failed"; }
  else
    "$T" remote install --user || die "tern remote install --user failed"
  fi
  enable_linger
  sleep 4
  cmd_info
}

cmd_restart() {
  T=$(find_tern) || { tern_missing; exit 1; }
  case "$OS" in
    Darwin)
      if launchctl list 2>/dev/null | awk -v l="$LABEL" '$3==l {f=1} END {exit !f}'; then
        # kickstart needs the exact domain and often can't find this job; stop/start use the caller's domain.
        launchctl stop "$LABEL"; sleep 3; launchctl start "$LABEL"
      else
        "$T" remote install --user || die "could not start the service"
      fi ;;
    *)
      systemctl --user restart tern-remote 2>/dev/null || "$T" remote install --user || die "could not start the service" ;;
  esac
  sleep 6
  pid=$(service_pid)
  [ -n "$pid" ] || die "service is not running after restart; see: sh tern-host.sh logs"
  say "service running (pid $pid), relay connections: $(relay_conns "$pid")"
}

cmd_stop_service() {
  case "$OS" in
    Darwin)
      launchctl stop "$LABEL" 2>/dev/null
      launchctl unload -w "$HOME/Library/LaunchAgents/$LABEL.plist" 2>/dev/null
      launchctl unload -w "$HOME/Library/LaunchAgents/so.stencil.tern.remote-login.plist" 2>/dev/null ;;
    *) systemctl --user disable --now tern-remote 2>/dev/null ;;
  esac
  pkill -u "$(id -u)" -f 'tern remote serve' 2>/dev/null
  say "stopped. Also turn off Tern > Settings > Hosts > Sharing > Share sessions here, or Tern starts it again."
}

# ---------------------------------------------------------------- keys

valid_key() {
  case "$1" in
    ssh-ed25519\ * | ssh-rsa\ * | ecdsa-sha2-nistp*\ * | sk-ssh-ed25519@openssh.com\ * | sk-ecdsa-sha2-nistp256@openssh.com\ *) return 0 ;;
  esac
  return 1
}

cmd_authorize() {
  key=$(printf '%s' "$*" | tr -d '\r')
  valid_key "$key" || die "not an OpenSSH public key line (expected: ssh-ed25519 AAAA... comment)"
  blob=$(printf '%s\n' "$key" | awk '{print $2}')
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  [ -f "$AUTH_KEYS" ] || : > "$AUTH_KEYS"
  chmod 600 "$AUTH_KEYS"
  if grep -qF "$blob" "$AUTH_KEYS"; then
    say "already authorized"
  else
    if [ -s "$AUTH_KEYS" ] && [ "$(tail -c 1 "$AUTH_KEYS" | od -An -c | tr -d ' ')" != '\n' ]; then printf '\n' >> "$AUTH_KEYS"; fi
    printf '%s\n' "$key" >> "$AUTH_KEYS"
    say "authorized in $AUTH_KEYS"
  fi
  printf '%s\n' "$key" | ssh-keygen -lf - 2>/dev/null
}

cmd_unauthorize() {
  [ $# -ge 1 ] || die "usage: unauthorize PATTERN   (a comment like tern@PC, or part of the key)"
  [ -f "$AUTH_KEYS" ] || die "no $AUTH_KEYS"
  n=$(grep -cF -- "$1" "$AUTH_KEYS")
  [ "$n" -gt 0 ] || { say "no line matches '$1'"; return 0; }
  cp -p "$AUTH_KEYS" "$AUTH_KEYS.bak-remote-tern"
  tmp=$(mktemp)
  grep -vF -- "$1" "$AUTH_KEYS" > "$tmp"
  cat "$tmp" > "$AUTH_KEYS"; rm -f "$tmp"
  say "removed $n line(s); backup: $AUTH_KEYS.bak-remote-tern"
}

# ---------------------------------------------------------------- keep awake

pmset_value() { # SECTION(Battery|AC) KEY FILE
  awk -v s="$1" -v k="$2" '/Power:/ {cur=($1==s); next} cur && $1==k {print $2; exit}' "$3"
}

cmd_keep_awake() {
  mkdir -p "$DATA_DIR"
  pidf="$DATA_DIR/keep-awake.pid"
  sub=${1:-status}
  case "$OS:$sub" in
    *:on)
      hours=${2:-3}
      cmd_keep_awake off >/dev/null 2>&1
      if [ "$OS" = Darwin ]; then
        if [ "$hours" = 0 ]; then nohup caffeinate -ims >/dev/null 2>&1 &
        else nohup caffeinate -ims -t $((hours * 3600)) >/dev/null 2>&1 & fi
      else
        command -v systemd-inhibit >/dev/null 2>&1 || die "systemd-inhibit not found"
        if [ "$hours" = 0 ]; then nohup systemd-inhibit --what=idle --who=remote-tern --why="Tern host" --mode=block sleep infinity >/dev/null 2>&1 &
        else nohup systemd-inhibit --what=idle --who=remote-tern --why="Tern host" --mode=block sleep $((hours * 3600)) >/dev/null 2>&1 & fi
      fi
      echo $! > "$pidf"
      if [ "$hours" = 0 ]; then say "kept awake until 'keep-awake off' or reboot (pid $(cat "$pidf")); closing the lid still sleeps"
      else say "kept awake for $hours h (pid $(cat "$pidf")); closing the lid still sleeps"; fi ;;
    *:off)
      if [ -f "$pidf" ] && kill "$(cat "$pidf")" 2>/dev/null; then say "keep-awake stopped"; else say "no keep-awake running"; fi
      rm -f "$pidf" ;;
    Darwin:status)
      [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null && say "keep-awake: running (pid $(cat "$pidf"))" || say "keep-awake: not running"
      pmset -g custom | grep -E 'Power:|^ (sleep|displaysleep|disksleep|womp) '
      pmset -g | grep -E '^ sleep' ;;
    Darwin:permanent)
      before="$DATA_DIR/pmset-before.txt"
      [ -f "$before" ] || pmset -g custom > "$before"
      say "saved current power settings to $before"
      say "setting: never sleep on its own (battery and charger); the lid still sleeps it. sudo asks for this Mac's password:"
      sudo pmset -a sleep 0 && pmset -g custom | grep -E 'Power:|^ sleep ' ;;
    Darwin:restore)
      before="$DATA_DIR/pmset-before.txt"
      [ -f "$before" ] || die "nothing saved: 'keep-awake permanent' was not used here"
      args_b=""; args_c=""
      for k in sleep displaysleep disksleep womp; do
        v=$(pmset_value Battery "$k" "$before"); [ -n "$v" ] && args_b="$args_b $k $v"
        v=$(pmset_value AC "$k" "$before"); [ -n "$v" ] && args_c="$args_c $k $v"
      done
      say "restoring battery:$args_b | charger:$args_c (sudo asks for this Mac's password)"
      # shellcheck disable=SC2086
      { [ -z "$args_b" ] || sudo pmset -b $args_b; } && { [ -z "$args_c" ] || sudo pmset -c $args_c; } && rm -f "$before" && say "restored" ;;
    Linux:status)
      [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null && say "keep-awake: running (pid $(cat "$pidf"))" || say "keep-awake: not running"
      systemd-inhibit --list 2>/dev/null | grep -E 'WHO|remote-tern' ;;
    Linux:permanent | Linux:restore)
      say "Linux desktops set idle suspend in their own settings (GNOME: Settings > Power > Automatic Suspend)."
      say "Servers normally never suspend. 'keep-awake on 0' holds an idle inhibitor until reboot." ;;
    *) die "usage: keep-awake on [HOURS, 0=until off]|off|status|permanent|restore" ;;
  esac
}

# ---------------------------------------------------------------- watchdog

script_copy() {
  mkdir -p "$DATA_DIR"
  dest="$DATA_DIR/tern-host.sh"
  case "$0" in
    */tern-host.sh | tern-host.sh) [ -f "$0" ] && cp "$0" "$dest" ;;
    *) curl -fsSL "$REMOTE_TERN_RAW/tern-host.sh" -o "$dest" || die "could not download tern-host.sh" ;;
  esac
  [ -s "$dest" ] || die "no copy of tern-host.sh at $dest"
  chmod 755 "$dest"
  say "$dest"
}

cmd_watchdog() {
  mkdir -p "$DATA_DIR"
  wlog="$DATA_DIR/watchdog.log"
  case "${1:-status}" in
    run)
      countf="$DATA_DIR/watchdog.count"
      pid=$(service_pid)
      if [ -z "$pid" ]; then
        say "$(date '+%F %T') service not running: starting it" >> "$wlog"
        cmd_restart >> "$wlog" 2>&1; echo 0 > "$countf"; return 0
      fi
      if [ "$(relay_conns "$pid")" -gt 0 ]; then echo 0 > "$countf"; return 0; fi
      c=$(( $(cat "$countf" 2>/dev/null || echo 0) + 1 ))
      echo "$c" > "$countf"
      if [ "$c" -ge 3 ]; then
        say "$(date '+%F %T') no relay link for $c checks: restarting the service" >> "$wlog"
        cmd_restart >> "$wlog" 2>&1; echo 0 > "$countf"
      fi ;;
    install)
      copy=$(script_copy) || exit 1
      case "$OS" in
        Darwin)
          plist="$HOME/Library/LaunchAgents/$WATCHDOG_LABEL.plist"
          mkdir -p "$HOME/Library/LaunchAgents"
          cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$WATCHDOG_LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$copy</string><string>watchdog</string><string>run</string></array>
  <key>StartInterval</key><integer>60</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardErrorPath</key><string>$wlog</string>
</dict>
</plist>
EOF
          launchctl unload "$plist" 2>/dev/null
          launchctl load -w "$plist" || die "launchctl load failed"
          say "watchdog installed: $plist (checks every 60 s; log $wlog)" ;;
        *)
          udir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
          mkdir -p "$udir"
          cat > "$udir/remote-tern-watchdog.service" <<EOF
[Unit]
Description=remote-tern: restart Tern's remote service when it loses the relay

[Service]
Type=oneshot
ExecStart=/bin/sh $copy watchdog run
EOF
          cat > "$udir/remote-tern-watchdog.timer" <<EOF
[Unit]
Description=remote-tern watchdog every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=60s

[Install]
WantedBy=timers.target
EOF
          systemctl --user daemon-reload && systemctl --user enable --now remote-tern-watchdog.timer || die "could not enable the timer"
          enable_linger
          say "watchdog installed: $udir/remote-tern-watchdog.timer (log $wlog)" ;;
      esac ;;
    remove)
      case "$OS" in
        Darwin)
          plist="$HOME/Library/LaunchAgents/$WATCHDOG_LABEL.plist"
          launchctl unload -w "$plist" 2>/dev/null; rm -f "$plist" ;;
        *)
          udir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
          systemctl --user disable --now remote-tern-watchdog.timer 2>/dev/null
          rm -f "$udir/remote-tern-watchdog.service" "$udir/remote-tern-watchdog.timer"
          systemctl --user daemon-reload 2>/dev/null ;;
      esac
      rm -f "$DATA_DIR/watchdog.count" "$DATA_DIR/tern-host.sh"
      say "watchdog removed (log kept: $wlog)" ;;
    status)
      case "$OS" in
        Darwin) launchctl list 2>/dev/null | grep -F "$WATCHDOG_LABEL" || say "watchdog: not installed" ;;
        *) systemctl --user status remote-tern-watchdog.timer --no-pager 2>/dev/null | head -n 4 || say "watchdog: not installed" ;;
      esac
      [ -f "$wlog" ] && tail -n 5 "$wlog" ;;
    *) die "usage: watchdog install|remove|status|run" ;;
  esac
}

usage() {
  cat <<'EOF'
tern-host.sh - prepare and look after a Tern remote host (macOS / Linux)

  info                         tern, service, relay link, endpoint id, fingerprint, tailscale ip, authorized keys
  status                       info + recent service log
  install [--at-boot]          start Tern's per-user remote service (Linux: also enables linger)
  authorize 'ssh-ed25519 AAAA... comment'
                               let that client key log in (~/.ssh/authorized_keys)
  unauthorize PATTERN          remove matching key lines (backup kept)
  restart                      restart the service (macOS: launchctl stop/start)
  logs [N]                     last N service log lines
  keep-awake on [HOURS]|off|status|permanent|restore
                               stop idle sleep (lid still sleeps); permanent/restore change macOS power settings with sudo
  watchdog install|remove|status|run
                               every minute: restart the service when it has no relay link for 3 checks
  stop-service                 stop serving (also turn off Share sessions in Tern)
EOF
}

case "${1:-help}" in
  info) cmd_info ;;
  status) cmd_status ;;
  install) shift; cmd_install "$@" ;;
  authorize) shift; cmd_authorize "$@" ;;
  unauthorize) shift; cmd_unauthorize "$@" ;;
  restart) cmd_restart ;;
  logs) shift; show_logs "${1:-40}" ;;
  keep-awake) shift; cmd_keep_awake "$@" ;;
  watchdog) shift; cmd_watchdog "$@" ;;
  stop-service) cmd_stop_service ;;
  help | -h | --help) usage ;;
  *) usage; exit 2 ;;
esac
