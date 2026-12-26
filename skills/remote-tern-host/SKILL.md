---
name: remote-tern-host
description: Add, check, repair or remove a Tern remote host, so one computer's Tern window shows another machine's sessions (macOS, Linux or Windows; laptop, desktop, server or VM), in either direction. Picks the connection path (SSH setup, Tailscale, LAN/public UDP 8376, or Stencil's relay by endpoint id). When the host can't be reached over SSH, it has the person at the host share a terminal with sshx and drives that terminal from a browser to finish the host side. Authorizes this device's key, pins the host key, adds the host to Tern's list, proves it with `tern remote doctor` plus a stability watch, keeps laptop hosts awake, installs an optional relay watchdog, and undoes all of it on request. Use when the user types /remote-tern-host [host], says "add a remote tern host", "connect tern to my mac/laptop/server", "let my other laptop reach this machine in tern", "make this computer a tern host", "tern host not answering", or "remove the tern host".
---

# remote-tern-host

Makes a **host** (the machine whose shells the user wants) show up in the Tern window on a
**client** (the machine you, the agent, run on), and keeps it reachable.

`SCRIPTS` below means `<this skill's folder>/scripts`. `RAW` is where hosts download the host
script from:
`https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts`
(a fork sets its own; the scripts read `REMOTE_TERN_RAW`).

| Script | Runs on | Does |
|---|---|---|
| `tern-client.sh` (bash; Git Bash on Windows) | the client | preflight, this device's public key, add/trust a host, test and watch, forget, Tailscale lookup |
| `tern-host.sh` (POSIX sh) | a macOS or Linux host | info, install, authorize/unauthorize a key, status, logs, restart, keep-awake, watchdog, stop |
| `tern-host.ps1` (PowerShell 5+) | a Windows host | the same for Windows, plus `enable-ssh` |
| `sshx-cdp.mjs` (Node 22+) | the client | joins an sshx link in Chrome/Edge over CDP, types commands, takes screenshots |

`bash SCRIPTS/tern-client.sh help` (and `help` on the others) lists every command.

## Ground rules

1. **Ask before changing anything** beyond reading: installing or starting a service, adding or
   removing a key, power settings, the watchdog, firewall rules. Batch the questions into one
   form. Reading (info, status, logs, doctor) needs no question.
2. **Private keys never move.** Only public key lines (`ssh-ed25519 AAAA… comment`) go between
   machines. Never `cat` a private key, never copy one to a host.
3. **Never ask for or type passwords.** A `sudo` step is typed by the person at the host, in
   their own terminal or in the sshx window.
4. **An sshx link is a live shell on the host.** Keep it out of files, commits and logs. When
   done, close your tab and tell the user to stop sshx (Ctrl+C in its terminal).
5. **Commands the user copies:** plain ASCII quotes only. Chat apps turn `'` and `"` into
   curly quotes, which zsh and bash reject (`zsh: = not found`). Prefer commands with no
   quotes; put anything longer in a script call.
6. **Keep an undo ledger** in the conversation: machine, what changed, the undo command. The
   remove flow (section 7) replays it.
7. **Prove it.** Done means `tern-client.sh test` says `CONNECTED`, and a watch shows no drops
   (section 5). Report what you ran and what it printed.

## 1. Client preflight

```sh
bash SCRIPTS/tern-client.sh preflight
```

It prints this OS, the `tern` binary and version, Tern's config folder, saved hosts, whether this
machine already serves its own sessions, Tailscale state and IP, and whether `ssh` exists.
No `tern`: the user installs Tern first (https://stencil.so/tern) and opens it once.

## 2. Interview (one form)

Ask, with the preselected defaults below:

```html
<form>
  <fieldset><legend>Which machine should Tern reach?</legend>
    <label>Name or address (SSH alias, hostname, IP or Tailscale name) <input type="text" name="host"></label>
    <label>Username on it <input type="text" name="user"></label>
  </fieldset>
  <fieldset><legend>What does it run?</legend>
    <label><input type="radio" name="os" value="macos" checked> macOS</label>
    <label><input type="radio" name="os" value="linux"> Linux</label>
    <label><input type="radio" name="os" value="windows"> Windows</label>
  </fieldset>
  <fieldset><legend>How can I run commands on it?</legend>
    <label><input type="radio" name="access" value="ssh" checked> This machine can SSH into it</label>
    <label><input type="radio" name="access" value="person"> Someone at it will run the commands I give</label>
    <label><input type="radio" name="access" value="sshx"> Share its terminal with sshx and let me drive it</label>
    <label><input type="radio" name="access" value="self"> It's this machine: let my other devices reach it</label>
  </fieldset>
  <fieldset><legend>Is it a laptop that might go to sleep?</legend>
    <label><input type="radio" name="laptop" value="yes"> Yes</label>
    <label><input type="radio" name="laptop" value="no" checked> No</label>
  </fieldset>
</form>
```

No form tool: ask the same in one chat message. "ssh" picked: confirm with
`ssh -o BatchMode=yes -o ConnectTimeout=10 TARGET true` before relying on it. If it fails, fall
back to "person" or "sshx".

## 3. Pick the connection path

Tern tries a host's known ways together (saved address first, then private networks, then the
relay), so the address you save decides what it tries first.

| Path | Address saved in Tern | Needs | Verdict |
|---|---|---|---|
| **Tailscale** | `user@100.x.y.z` | both machines on the same tailnet | **Preferred.** No dependency on Stencil's relay. May run through Tailscale's DERP relay (`tailscale ping` says `via DERP`), which is fine. |
| **LAN or public UDP** | `user@hostname-or-ip` | UDP 8376 reachable (same LAN, or the port open) | Fastest. Lost when the laptop changes network. |
| **Stencil relay** | `user@<endpoint id>` (66 hex digits, starts `01`) | only internet on both sides | Works anywhere, but the relay has been seen ending host links and the host service sometimes not relinking for minutes. Add the watchdog (section 6). |

Choose: same tailnet (`bash SCRIPTS/tern-client.sh ts-find NAME` finds it, and `tailscale ping`
answers) → Tailscale. Else same LAN → LAN address. Else relay. The SSH path (4A) produces the
relay address on its own. After it, also add the tailnet or LAN address when one exists.

## 4. Set the host up

### 4A. This machine can SSH into the host

1. `ssh -o BatchMode=yes TARGET 'uname -sm'` works (Windows host: `ssh TARGET ver`).
2. Ask, then run `tern remote setup TARGET` (`[user@]host[:ssh-port]`, any `~/.ssh/config`
   alias). It installs Tern in the host user's home (no sudo), starts the per-user service,
   adds this device's key to the host's `authorized_keys` and pins the host key. Its last line
   is `Added NAME (user@<endpoint id>) to your hosts`.
   - Linux host, headless or reached by SSH only: also ask about
     `ssh TARGET 'loginctl enable-linger $USER'` (may need sudo there), so the service
     survives logout and starts at boot.
   - Windows host set up from a Windows client: Tern before the fix in stencil-hq/tern#809
     fails here. Fall back to 4B.
3. Go to section 5 with the printed `user@<endpoint id>`. A better path exists (section 3)?
   Get the host's facts with `ssh TARGET 'sh -s -- info' < SCRIPTS/tern-host.sh` and add that
   address too (4B step 6).

### 4B. A person at the host, or sshx

**Get a shell on the host.**
- *person*: give one command at a time in a code block, and ask them to paste the output back.
- *sshx*: ask the person at the host to run the line below, then paste you the whole link
  (`https://sshx.io/s/…#…`; the part after `#` is the decryption key, so it must be included):
  - macOS / Linux: `curl -sSf https://sshx.io/get | sh -s run` (runs without installing or sudo)
  - Windows PowerShell (x64; on ARM use `aarch64`):
    `iwr https://s3.amazonaws.com/sshx/sshx-x86_64-pc-windows-msvc.zip -UseBasicParsing -OutFile $env:TEMP\sshx.zip; Expand-Archive -Force $env:TEMP\sshx.zip $env:TEMP\sshx; & $env:TEMP\sshx\sshx.exe --shell cmd.exe`
  - **Windows quirk:** sshx starts the shell with an empty environment, and PowerShell can't
    even start without `SystemRoot`. That's why it runs `cmd.exe`. Your first command in that
    terminal starts PowerShell:
    `set SystemRoot=C:\Windows&& C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit`
    `tern-host.ps1` rebuilds the rest of the environment from the registry.

  Then open the link in a browser you can drive and work in its terminal.
  `references/sshx.md` has the exact technique, including the plain-Node fallback
  `node SCRIPTS/sshx-cdp.mjs`. In short:
  - use a full-size Chrome window, not a small picture-in-picture view;
  - join with a name;
  - type with *insert text*, never per-key typing (it drops characters);
  - read results from screenshots;
  - keep output narrow (`| cut -c1-110`).

**Host steps** (the same over either channel; Windows lines follow each Unix line):

1. Load the host script and read the host's state:
   ```sh
   curl -fsSL RAW/tern-host.sh -o ~/tern-host.sh && sh ~/tern-host.sh info
   ```
   ```powershell
   $rt = [scriptblock]::Create((iwr RAW/tern-host.ps1 -UseBasicParsing).Content); & $rt info
   ```
   - On Windows, `& $rt …` runs every later command in the same PowerShell window, for example
     `& $rt authorize '…'`. A script block isn't subject to the execution policy, and nothing is
     saved to disk.
   - Below, `sh ~/tern-host.sh X` means `& $rt X` on Windows.
   - `info` ends with a `REMOTE-TERN-HOST …` line holding `endpoint_id`, `fingerprint`,
     `tailscale_ip`, `service` and `relay`.
2. **No Tern on the host:**
   - macOS or Windows: the user installs the Tern app (it needs their Stencil access) and opens
     it once.
   - Linux: Tern is installed from a client over SSH (4A), so use any machine that can SSH in.
3. **Service not running:** ask, then run `sh ~/tern-host.sh install`, adding `--at-boot` for an
   unattended Mac (`& $rt install` on Windows). In the Tern app on the host, **Settings ›
   Hosts › Sharing › Share sessions** must be on; the service refuses to start while it's off. On
   macOS, `install` warns if an old system service plist
   (`/Library/LaunchDaemons/so.stencil.tern.remote.plist`) could take UDP 8376 at boot.
4. **This device's key**, on the client:
   ```sh
   bash SCRIPTS/tern-client.sh device-key
   ```
   It prints one public line that Tern offers when it logs in. It uses Tern's published device
   key, or an `~/.ssh` key Tern offers. If neither exists, `device-key --generate` creates
   `~/.ssh/id_ed25519` (ask first).
5. **Authorize it on the host** (ask first), with plain single quotes around the line:
   `sh ~/tern-host.sh authorize 'ssh-ed25519 AAAA… comment'`
   (`& $rt authorize 'ssh-ed25519 AAAA… comment'` on Windows). Tern's per-user
   service accepts exactly the keys in that user's `~/.ssh/authorized_keys`. If the host runs an
   SSH server, the same key also opens normal SSH; tell the user.
6. **Add it on the client** with the address chosen in section 3:
   ```sh
   bash SCRIPTS/tern-client.sh add-host USER@ADDRESS "Name" --fingerprint SHA256:…
   ```
   - An endpoint id needs no fingerprint, because the id is the key. A Tailscale or LAN address
     gets the fingerprint from `info`, which pins it with `tern remote trust`.
   - `add-host` also saves the host in Tern's `hosts` file with its display name.
   - Tell the user the host is under **Switch host…** (Ctrl+Shift+J / ⌃⌘H). If an open Tern window
     doesn't list it, restarting Tern reloads the file, or they can add it once with **Add remote
     host…** (Ctrl+Shift+Y / ⌃⌘N).
7. **Laptop host:** ask, then keep it awake. Closing the lid still sleeps it either way.
   - for now: `sh ~/tern-host.sh keep-awake on 3` (hours; `0` = until `off` or reboot);
   - for good: `sh ~/tern-host.sh keep-awake permanent` (macOS: sudo typed at the host; it saves
     the old values first, so `keep-awake restore` puts them back).
8. **Relay path only:** offer `sh ~/tern-host.sh watchdog install`. Every minute it checks that
   the service is running and holds its relay connection, and restarts it after 3 failed checks
   in a row.
9. **sshx used:** close your tab, and ask the user to stop sshx with Ctrl+C.

### 4C. This machine is the host (other devices connect to it)

Run the host script here: `sh SCRIPTS/tern-host.sh info`, or on Windows
`powershell -NoProfile -ExecutionPolicy Bypass -File SCRIPTS/tern-host.ps1 info`. Then `install`
if the service is stopped (Share sessions on). On every device that should connect:

- run `tern-client.sh device-key` there and `authorize` that line here;
- give that device the `add-host` command with this machine's best address and fingerprint
  from `info`.

A device that can SSH here can use 4A instead. On a Windows host, that needs Windows' OpenSSH
Server: `tern-host.ps1 enable-ssh`, from an elevated PowerShell.

## 5. Verify (definition of done)

```sh
bash SCRIPTS/tern-client.sh test USER@ADDRESS            # one full doctor run + verdict
bash SCRIPTS/tern-client.sh test USER@ADDRESS --watch 10 # 10 checks ~12 s apart
```

The verdict line is one of `CONNECTED`, `NOT-LINKED`, `UNREACHABLE`, `UNTRUSTED` or `DENIED`,
each with its fix. Done = `CONNECTED`, a watch with no failures, and the host in
`tern remote hosts` under its name. Report:

- the path;
- the address saved;
- what changed on each machine (the ledger);
- how to open the host in Tern.

## 6. Repair: "host not answering"

Run `tern-client.sh test SPEC` and follow its verdict, then `references/troubleshooting.md`:

| Verdict | Likely cause | Fix |
|---|---|---|
| `NOT-LINKED` (relay address) | the host is asleep, or its service lost the relay link and didn't relink | check `pmset -g log` (Mac) for sleep → keep-awake; else `tern-host.sh restart`, then `watchdog install`; better: switch to Tailscale |
| `UNREACHABLE` (IP address) | the host is offline or asleep, UDP 8376 is blocked, or the service is stopped | `tailscale ping`, then `tern-host.sh status` on the host |
| `UNTRUSTED` | no pin for this address | compare with the host's `info` fingerprint, then `add-host … --fingerprint` |
| `DENIED` | this device's key isn't in the host user's `authorized_keys` | `device-key` here, `authorize` there |
| Key mismatch (`not the pinned one`) | the host was reinstalled, or the other service (system vs per-user) answered | verify the new fingerprint at the host, `forget`, then add again |

## 7. Remove (undo)

Ask first, then replay the ledger:

- **Client:** `bash SCRIPTS/tern-client.sh forget SPEC` removes the saved host, its pinned key and
  its remembered direct address, and backs up each file it touches.
- **Host:**
  - `sh ~/tern-host.sh unauthorize 'tern@CLIENTNAME'`, or any unique part of the key line;
  - `keep-awake off`, and `keep-awake restore` if `permanent` was used;
  - `watchdog remove`;
  - `stop-service`, only if the user wants the host to stop serving entirely; it says to also
    turn off Share sessions in Tern there;
  - delete `~/tern-host.sh` if it was downloaded.
- Confirm with `tern remote hosts` on the client and `info` on the host.
