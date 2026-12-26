<p align="center">
  <img src="assets/banner.svg" alt="remote-tern: connect Tern to any machine, and keep it connected" width="100%">
</p>

<p align="center">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-7c5cff?style=flat-square"></a>
  <img alt="macOS | Linux | Windows" src="https://img.shields.io/badge/hosts-macOS%20%7C%20Linux%20%7C%20Windows-22d3ee?style=flat-square">
  <img alt="Agent skill" src="https://img.shields.io/badge/agent%20skill-%2Fremote--tern--host-a78bfa?style=flat-square">
  <img alt="Paths: Tailscale, LAN, relay" src="https://img.shields.io/badge/paths-Tailscale%20%C2%B7%20LAN%20%C2%B7%20relay-2dd4bf?style=flat-square">
  <img alt="No dependencies" src="https://img.shields.io/badge/deps-none-fbbf24?style=flat-square">
</p>

<p align="center">
  <b>An agent skill that adds any machine to your <a href="https://stencil.so/tern">Tern</a> window, proves it works, and keeps it working.</b><br>
  Laptop, desktop, server or VM. macOS, Linux or Windows. Either direction. With or without SSH.
</p>

---

## Why this exists

Tern can show another machine's shells in your window, and when that machine is a server you
can SSH into, it's one command: `tern remote setup user@host`. Real life is messier. We set
out to add a MacBook to a Windows PC's Tern and hit every one of these in a single afternoon:

| What went wrong | What the skill does about it |
|---|---|
| 🔒 **The Mac wasn't reachable over SSH** from the PC, so `tern remote setup` was useless | Sets the host up by hand. Someone at the Mac shares a terminal with **sshx**, and the agent finishes the setup through a browser. |
| 📡 **Stencil's relay dropped the host's link**, and Tern's service didn't reconnect for minutes, while the Mac was wide awake | Prefers **Tailscale** (no Tern relay involved). Otherwise offers a **watchdog** that restarts the service after 3 checks without a relay link. |
| 😴 **The MacBook went to sleep ~3 minutes after the last keypress** on battery, taking Tern with it | Offers **keep-awake**: for a few hours, or permanently with the old power settings saved so they can be restored. Closing the lid still sleeps it. |
| 🧩 `launchctl kickstart` said **"Could not find service"** for Tern's agent | `restart` uses `launchctl stop`/`start`, which work. |
| 🪤 `tern remote doctor --host` **checked a stale system service** and reported the healthy one as a conflict | `status` checks the per-user service that really runs, and `install` warns about the stale plist. |
| ✏️ Commands copied from chat got **curly quotes**: `zsh: = not found` | Commands for people need no quotes. The agent types into sshx itself. |
| 🪟 **sshx gives Windows shells an empty environment**, so PowerShell dies with `8009001d` | A one-line bootstrap starts PowerShell, and the Windows host script rebuilds its environment from the registry. |
| 🫥 PowerShell got **no output from `tern.exe`** (a GUI-subsystem binary) | The Windows script uses `tern.com`, its console twin. |
| 🔑 Git Bash's `ssh-keygen` **couldn't read Windows OpenSSH keys** | The client script uses Windows' own `ssh-keygen`. |

Each fix is in the scripts, and each failure is written up in
[`troubleshooting.md`](skills/remote-tern-host/references/troubleshooting.md), so the next
person, or the next agent, doesn't spend the afternoon on it.

## How it works

<p align="center">
  <img src="assets/paths.svg" alt="Connection paths: Tailscale first, then LAN, then Stencil's relay" width="100%">
</p>

```mermaid
flowchart LR
  A(["/remote-tern-host"]) --> B["Preflight<br/>tern · hosts · tailscale · ssh"]
  B --> C{How can the agent<br/>run commands on the host?}
  C -->|SSH works| D[tern remote setup]
  C -->|A person is there| E[One command at a time]
  C -->|Nobody, or easier| F[sshx link<br/>agent drives a browser]
  C -->|It's this machine| G[Host script runs here]
  E & F & G --> H[Host script<br/>info · install · authorize<br/>keep-awake · watchdog]
  D & H --> I{Best path}
  I -->|same tailnet| J["user@100.x.y.z"]
  I -->|same LAN| K["user@host"]
  I -->|anywhere| L["user@endpoint-id"]
  J & K & L --> M([test + watch<br/>CONNECTED])
```

**The sshx path**, for a host that SSH can't reach:

```mermaid
sequenceDiagram
  autonumber
  participant U as Person at the host
  participant H as Host
  participant A as Agent (client)
  participant T as Tern (client)
  U->>H: curl -sSf https://sshx.io/get | sh -s run
  H-->>U: https://sshx.io/s/…#key
  U->>A: pastes the link
  A->>H: joins in Chrome, types: tern-host.sh info
  H-->>A: endpoint id · fingerprint · tailscale ip
  A->>A: tern-client.sh device-key
  A->>H: tern-host.sh authorize 'ssh-ed25519 …'
  A->>T: tern-client.sh add-host user@100.x.y.z --fingerprint …
  T->>H: QUIC on UDP 8376, key login
  H-->>T: accepted
  A->>U: done: close sshx (Ctrl+C)
```

<p align="center">
  <img src="assets/demo.svg" alt="Terminal: add-host pins the key and saves the host, then a watch shows it stays connected" width="92%">
</p>

## Quick start

```sh
git clone https://github.com/hash3liZer/remote-tern.git
cd remote-tern
./install.sh                  # into ~/.claude/skills and/or ~/.agents/skills, whichever exist
```

Windows PowerShell: `.\install.ps1` (or `.\install.ps1 -Dest C:\path\to\skills`).

Then just ask your agent:

> `/remote-tern-host my-macbook`
> "add my Linux box as a Tern host"
> "let my other laptop reach this PC in Tern"
> "the MacBook host isn't answering"
> "remove the Mac from Tern"

The skill asks once (which host, what OS, how it can reach it, whether it's a laptop), asks
before every change, and reports what it ran and what changed on each machine.

## What's in the box

| | Runs on | What it does |
|---|---|---|
| [`SKILL.md`](skills/remote-tern-host/SKILL.md) | your agent | The workflow: interview → path choice → setup → verify → repair → remove |
| [`tern-client.sh`](skills/remote-tern-host/scripts/tern-client.sh) | the client (bash; Git Bash on Windows) | `preflight` · `device-key` · `add-host` · `test --watch` · `forget` · `setup-ssh` · `ts-find` |
| [`tern-host.sh`](skills/remote-tern-host/scripts/tern-host.sh) | macOS / Linux host (POSIX sh) | `info` · `install` · `authorize` · `unauthorize` · `status` · `logs` · `restart` · `keep-awake` · `watchdog` · `stop-service` |
| [`tern-host.ps1`](skills/remote-tern-host/scripts/tern-host.ps1) | Windows host (PowerShell 5.1+) | the same, plus `enable-ssh`; repairs an empty environment |
| [`sshx-cdp.mjs`](skills/remote-tern-host/scripts/sshx-cdp.mjs) | the client (Node 22+, no deps) | joins an sshx link in Chrome/Edge over CDP, types commands, takes screenshots |
| [`sshx.md`](skills/remote-tern-host/references/sshx.md) | reference | driving sshx reliably: full-size window, insert-text typing, the Windows bootstrap |
| [`troubleshooting.md`](skills/remote-tern-host/references/troubleshooting.md) | reference | every failure seen so far, and its fix |

### `test` verdicts

| Verdict | Means | Usual fix |
|---|---|---|
| 🟢 `CONNECTED` | logged in | — |
| 🟡 `NOT-LINKED` | the host has no relay link (asleep, service stopped, link dropped) | `restart`, `watchdog install`, or switch to Tailscale |
| 🔴 `UNREACHABLE` | nothing answers on UDP 8376 at that address | wake it, start the service, open the port |
| 🟠 `UNTRUSTED` | no pinned key for that address | `add-host … --fingerprint` from the host's `info` |
| ⛔ `DENIED` | the host doesn't know this device's key | `device-key` here, `authorize` there |

## Use the scripts without an agent

```sh
# on the machine to reach (macOS / Linux)
curl -fsSL https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts/tern-host.sh -o ~/tern-host.sh
sh ~/tern-host.sh info
sh ~/tern-host.sh authorize 'ssh-ed25519 AAAA... tern@my-laptop'
sh ~/tern-host.sh keep-awake on 3
```

```powershell
# on a Windows machine to reach: a script block, so no file and no execution-policy change
$rt = [scriptblock]::Create((iwr https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts/tern-host.ps1 -UseBasicParsing).Content)
& $rt info
& $rt authorize 'ssh-ed25519 AAAA... tern@my-laptop'
```

```sh
# on the machine with the Tern window
bash skills/remote-tern-host/scripts/tern-client.sh device-key
bash skills/remote-tern-host/scripts/tern-client.sh add-host me@100.101.102.103 "MacBook" --fingerprint SHA256:...
bash skills/remote-tern-host/scripts/tern-client.sh test me@100.101.102.103 --watch 10
```

## Requirements

- **Tern** on both ends: the app on macOS and Windows (open it once). A Linux host gets it
  through `tern remote setup` from any machine that can SSH in.
- **Client:** bash (Git Bash on Windows) and OpenSSH's `ssh-keygen`. For sshx: Node 22+, and
  Chrome or Edge started with `--remote-debugging-port`.
- **Recommended:** Tailscale on both machines, for the steadiest path.

## Security

- Tern's per-user host service accepts **exactly** the keys in that user's
  `~/.ssh/authorized_keys`. If the host also runs an SSH server, the same key opens normal SSH.
- **Private keys never move.** Only public key lines go between machines. The agent never
  types a password: `sudo` prompts are for the person at the host.
- **An sshx link is a live shell** on the host. Share it only with the agent, and stop sshx
  (Ctrl+C) when done.
- **Pin a fingerprint only after reading it on the host** (`info`). An endpoint id is the key
  itself, so it needs no pin.
- **Everything is undoable:** `forget` on the client; `unauthorize`, `keep-awake off|restore`,
  `watchdog remove` and `stop-service` on the host. File edits leave a `.bak-remote-tern` backup.

## Forks

Hosts download the host script from this repo's raw URL. A fork sets `REMOTE_TERN_RAW` to its
own `…/skills/remote-tern-host/scripts` URL. The macOS/Linux watchdog downloads itself from
there too.

## License

[MIT](LICENSE) © hash3liZer
