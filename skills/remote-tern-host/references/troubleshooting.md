# Troubleshooting Tern remote hosts

Start with `bash SCRIPTS/tern-client.sh test USER@ADDRESS` on the client and `status` on the
host (`sh tern-host.sh status` / `tern-host.ps1 status`). Each row below is a failure that has
actually happened.

## The host doesn't answer

| What you see | Cause | Fix |
|---|---|---|
| `FAIL linked … the host is not linked to https://my.omp.sh/` while the host is awake | The relay ended the host's link (`the relay ended the link` / `the link to the relay broke` in the host log), and the service did not relink. This went on for minutes, with no TCP connection to port 443 left on the host. | `tern-host.sh restart`. To stop it recurring: `watchdog install`, or switch the saved address to Tailscale. |
| `FAIL linked` and the host is a laptop | The laptop slept. Its network is down while asleep, and a service that slept sometimes doesn't relink after waking. | macOS: `pmset -g log \| grep -E ' Sleep  \| Wake  '` shows sleeps. Then `keep-awake on N` or `permanent`, then `restart`. |
| `warn linked … the relay did not answer within 5s` | The relay itself was slow | Retry once. A healthy host turns `ok` on the next run. |
| `UNREACHABLE` on a Tailscale or LAN address | The host is offline or asleep, its service is stopped, or a firewall drops UDP 8376 | `tailscale ping HOST`. On the host: `status`. On Linux: `ufw allow 8376/udp` (ask first). |
| `warn direct … still on the relay 7 s after the login` | UDP can't get through directly (hard NAT, guest Wi-Fi, firewall) | Harmless: the session runs over the relay. Use Tailscale for a steadier path. |
| `tailscale ping` says `via DERP(xxx)`, `direct connection not established` | Tailscale relays through DERP (a hard NAT on one side) | Works fine, with 150-300 ms latency. Nothing to fix. |
| A Linux host stops answering and SSH hangs too | The host itself is stuck (for example a VPS disk stall). The service freezes with it. | Check `cat /proc/pressure/io` and `journalctl -k \| grep 'blocked for more'`. The fix is on the host or with its provider. |

## Login and keys

| What you see | Cause | Fix |
|---|---|---|
| `skip auth … the host key must be pinned` / `UNTRUSTED` | No pin for this address (endpoint ids need none) | Get `fingerprint` from the host's `info`, then `add-host … --fingerprint SHA256:…` |
| `the host key is not the pinned one` | The host was reinstalled, its key changed, or the other service answered (macOS system and per-user services have different keys) | Verify the new fingerprint at the host, then `forget` and add again. Never trust a changed key without checking it at the host. |
| `DENIED`, permission denied | The client's key isn't in the host user's `~/.ssh/authorized_keys` (the per-user service accepts exactly those keys) | `tern-client.sh device-key`, then `tern-host.sh authorize '…'` |
| `device-key` can't print Tern's device key | Tern keeps its own device key (`tern@HOSTNAME`) in the OS secret store and doesn't always write `device.pub` | Copy it from **Add remote host…** ("This device", Copy). Or from a host already set up, where it's in `~/.ssh/authorized_keys`. Or use `device-key --generate`. |
| `warn agent … openssh-ssh-agent … cannot find the file` | No ssh-agent is running on Windows | Harmless: Tern reads key files directly |
| From 2027-01-07: a host refused as legacy | A host or pin from before Tern's post-quantum keys | Connect by the new endpoint id, or `tern remote trust` the new fingerprint |

## macOS host specifics

- **Per-user service:** launch agent `so.stencil.tern.remote`
  (`~/Library/LaunchAgents/so.stencil.tern.remote.plist`, `LimitLoadToSessionType Background`).
  It runs `tern remote serve --user --state-dir ~/Library/Application Support/Tern`. Its log
  is `~/Library/Logs/tern-remote.log`, not the unified log, so `log show --process tern` shows
  nothing useful.
- **Restarting:** `launchctl kickstart -k gui/$UID/…` or `user/$UID/…` can fail with
  "Could not find service". `launchctl stop so.stencil.tern.remote; launchctl start
  so.stencil.tern.remote` works, because `stop`/`start` use the same domain `launchctl list`
  shows. `tern-host.sh restart` does this.
- **`tern remote doctor --host` checks the wrong service:** if
  `/Library/LaunchDaemons/so.stencil.tern.remote.plist` exists, doctor checks that system
  service. It reports `installed … but unknown to the service manager` and
  `UDP 8376 is held by pid N (tern) while the service is not running`, even though pid N is
  your healthy per-user service. Use `tern-host.sh status`. Move the stale plist aside, or it
  can take UDP 8376 at boot.
- **Sleep:** on battery the defaults can be `sleep 1` with `displaysleep 2`, so the Mac sleeps
  about 3 minutes after the last input, and Tern goes with it. `keep-awake on 3` (caffeinate
  `-ims`) or `permanent` (`pmset -a sleep 0`, old values saved for `restore`) keep it up. The
  lid always sleeps it.
- **Wake for network access (`womp`):** only wakes a sleeping Mac for some traffic. Tern's
  service doesn't count on it.

## Linux host specifics

- **Per-user systemd unit:** `~/.config/systemd/user/tern-remote.service`. Logs:
  `journalctl --user -u tern-remote`. Without linger, the service dies at logout and doesn't
  start at boot: `loginctl enable-linger $USER`.
- **Firewall:** UDP 8376 must be open for direct connections (`ufw allow 8376/udp`). The relay
  and Tailscale paths don't need it.
- **Linux as the client:** Tern keeps its host list in `~/.config/tern/hosts` and its pins in
  `~/.config/tern/known_hosts`.
  - With no desktop keyring (GNOME Keyring, KWallet), Tern prints
    `the system's secret store failed; keeping secrets in owner-only files`. That's harmless.
  - A headless box may have no device key and no `~/.ssh` key, so `device-key` finds nothing.
    Use `device-key --generate`.
  - `tern` may be missing from a non-interactive shell's PATH. The scripts also look in
    `~/.local/bin`.

## Windows host specifics

- **Per-user service:** `tern remote serve --user`, started at sign-in by `HKCU\…\Run\so.stencil.tern.remote`.
  It refuses to start while **Settings › Hosts › Sharing › Share sessions** is off. Log:
  `%LOCALAPPDATA%\Tern\remote.log`. Accepted keys: `%USERPROFILE%\.ssh\authorized_keys`.
- **Through sshx:** the shell starts with an empty environment. PowerShell fails with
  `error 8009001d`, and `%SystemRoot%`/`%USERPROFILE%` print literally in cmd. Start PowerShell
  from cmd with `set SystemRoot=C:\Windows&& C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit`.
  `tern-host.ps1` repairs the rest (see `sshx.md`).
- **Output from `tern.exe`:** it's a GUI-subsystem binary, so PowerShell doesn't capture its
  output. Use `tern.com`, its console twin, which `tern-host.ps1` picks automatically. Git Bash
  captures either.
- **Git Bash's own `ssh-keygen`** can fail on keys made by Windows OpenSSH
  (`error in libcrypto: unsupported`). Use `C:\Windows\System32\OpenSSH\ssh-keygen.exe`, which
  `tern-client.sh` picks.
- **Setup over SSH:** `tern remote setup` from another computer needs Windows' OpenSSH Server
  (`tern-host.ps1 enable-ssh`, admin). Setting up a Windows host from a Windows client fails
  in Tern before the fix in stencil-hq/tern#809. Use the manual path (authorize + add-host).

## Typing commands for a person

- Chat apps turn `'` `"` into curly quotes. zsh then says `zsh: = not found` or
  `command not found: error`. Give commands without quotes, or tell them to retype the quotes.
- A heredoc or multi-line paste can break in some terminals. Run one line per command.
