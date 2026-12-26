# remote-tern

An agent skill, `/remote-tern-host`, for connecting [Tern](https://stencil.so/tern) windows to
other machines. It sets up remote hosts and keeps them working. Any machine can be the host:
a laptop, desktop, server or VM, on macOS, Linux or Windows, and in either direction. It
handles the easy case (the host is reachable over SSH) and the hard ones: no SSH, NAT on both
sides, sleeping laptops, a flaky relay.

## What the skill does

```mermaid
flowchart TD
  A[/remote-tern-host/] --> B[Client preflight: tern, saved hosts, tailscale, ssh]
  B --> C{How can the agent run commands on the host?}
  C -->|SSH works| D[tern remote setup]
  C -->|A person is at the host| E[Agent hands over commands one at a time]
  C -->|Nobody, or easier| F[Person runs sshx, agent drives it from a browser]
  C -->|The host is this machine| G[Run the host script here]
  E & F & G --> H[Host script: info, install, authorize client key, keep-awake, watchdog]
  D & H --> I{Best path}
  I -->|Same tailnet| J[user@100.x.y.z + pinned fingerprint]
  I -->|Same LAN or open UDP 8376| K[user@host + pinned fingerprint]
  I -->|Otherwise| L[user@endpoint-id through Stencil's relay]
  J & K & L --> M[tern-client.sh test + --watch: CONNECTED, no drops]
```

- **Picks the connection path:** Tailscale, then LAN or public UDP 8376, then Stencil's relay
  by endpoint id. In practice the relay drops host links, so the skill prefers Tailscale and
  offers a watchdog.
- **No SSH needed:** the person at the host runs one `sshx` line. The agent joins the link from
  a browser it can drive and runs the host steps itself.
- **Keys:**
  - authorizes this device's public key on the host;
  - pins the host's fingerprint here;
  - never moves a private key, never types a password.
- **Laptop hosts:** keep-awake for a few hours or permanently. It saves the old power settings,
  so `restore` puts them back.
- **Proves it:** `tern remote doctor` with a plain verdict (`CONNECTED`, `NOT-LINKED`,
  `UNREACHABLE`, `UNTRUSTED`, `DENIED`), plus a stability watch.
- **Undoes everything:** forgets the host, its pin and its remembered address here, and removes
  the key, keep-awake and watchdog on the host.

## Install

The skill is a folder with a `SKILL.md`. Copy it to wherever your agent loads skills from.

```sh
git clone https://github.com/hash3liZer/remote-tern.git
cd remote-tern
./install.sh                 # copies to ~/.claude/skills and/or ~/.agents/skills (whichever exist)
./install.sh ~/my/skills     # or a folder of your choice
```

Windows PowerShell: `.\install.ps1` (or `.\install.ps1 -Dest C:\path\to\skills`).

Then ask your agent: `/remote-tern-host my-macbook`, "add my Linux box as a Tern host", or
"let my other laptop reach this PC in Tern".

## What's inside

```
skills/remote-tern-host/
  SKILL.md                     the workflow the agent follows
  scripts/tern-client.sh       client: preflight, device-key, add-host, test/watch, forget, setup-ssh, ts-find
  scripts/tern-host.sh         macOS/Linux host: info, install, authorize, restart, logs, keep-awake, watchdog, stop-service
  scripts/tern-host.ps1        Windows host: the same, plus enable-ssh
  scripts/sshx-cdp.mjs         drives an sshx link in Chrome/Edge over CDP (Node 22+, no dependencies)
  references/sshx.md           how to drive sshx reliably
  references/troubleshooting.md every failure seen so far, with its fix
```

The scripts also work without an agent. Each one has a `help` command:

```sh
# on the machine to reach (macOS/Linux)
curl -fsSL https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts/tern-host.sh -o ~/tern-host.sh
sh ~/tern-host.sh info
sh ~/tern-host.sh authorize 'ssh-ed25519 AAAA... tern@my-laptop'

# on the machine with the Tern window
bash skills/remote-tern-host/scripts/tern-client.sh device-key
bash skills/remote-tern-host/scripts/tern-client.sh add-host me@100.101.102.103 "MacBook" --fingerprint SHA256:...
bash skills/remote-tern-host/scripts/tern-client.sh test me@100.101.102.103 --watch 10
```

```powershell
# on a Windows machine to reach (a script block: no file, no execution-policy change)
$rt = [scriptblock]::Create((iwr https://raw.githubusercontent.com/hash3liZer/remote-tern/main/skills/remote-tern-host/scripts/tern-host.ps1 -UseBasicParsing).Content)
& $rt info
& $rt authorize 'ssh-ed25519 AAAA... tern@my-laptop'
```

A fork should point hosts at its own copy: set `REMOTE_TERN_RAW` to the fork's raw `scripts`
URL. The host script's watchdog downloads itself from there.

## Requirements

- Tern on the client, and on the host (the Tern app on macOS and Windows; a Linux host gets it
  through `tern remote setup` from any machine that can SSH in).
- Client scripts: bash (Git Bash on Windows) and OpenSSH's `ssh-keygen`. `sshx-cdp.mjs` needs
  Node 22+ and a Chrome or Edge started with `--remote-debugging-port`.
- Optional: Tailscale on both machines for the steadiest path.

## Security notes

- Tern's per-user host service lets in exactly the keys in that user's `~/.ssh/authorized_keys`.
  If the host also runs an SSH server, the same key opens normal SSH.
- An sshx link is a live shell on the host. Share it only with the agent, and stop sshx
  (Ctrl+C) when done.
- Pin fingerprints only after reading them on the host (`info`). An endpoint id is the key
  itself, so no pin is needed.

## License

MIT, see [LICENSE](LICENSE).
