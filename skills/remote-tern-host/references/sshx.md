# Driving a host through sshx

sshx (https://sshx.io) shares a terminal through a link. The person at the host starts it; you
join from a browser on the client and type the host-side commands yourself. The link is
end-to-end encrypted: the part after `#` is the key, so you need the whole link.

## Starting sshx on the host (the person at the host does this)

| Host | Command | Notes |
|---|---|---|
| macOS / Linux | `curl -sSf https://sshx.io/get \| sh -s run` | downloads to a temp folder and runs it; no install, no sudo |
| macOS / Linux, installed | `curl -sSf https://sshx.io/get \| sh` then `sshx` | installs to `/usr/local/bin` (may ask for sudo) |
| Windows x64 (PowerShell) | `iwr https://s3.amazonaws.com/sshx/sshx-x86_64-pc-windows-msvc.zip -UseBasicParsing -OutFile $env:TEMP\sshx.zip; Expand-Archive -Force $env:TEMP\sshx.zip $env:TEMP\sshx; & $env:TEMP\sshx\sshx.exe --shell cmd.exe` | ARM64: `sshx-aarch64-pc-windows-msvc.zip`. Without `--shell`, sshx picks Git Bash if installed, else cmd |

sshx prints `Link: https://sshx.io/s/<id>#<key>`. They paste that whole line to you. It keeps
running until they press Ctrl+C in that terminal, which ends the session for everyone.

### Windows hosts: start PowerShell yourself

sshx on Windows starts its shell with an **empty environment**: no `SystemRoot`,
`USERPROFILE`, `LOCALAPPDATA` or `PATH`. PowerShell then dies with
`Internal Windows PowerShell error. Loading managed Windows PowerShell failed with error 8009001d`
(sshx's own source notes it). In the `cmd.exe` terminal, start PowerShell with `SystemRoot`
set:

```bat
set SystemRoot=C:\Windows&& C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit
```

Then load the host script as a script block. It rebuilds the rest of this PowerShell's
environment from the registry before it does anything:

```powershell
$rt = [scriptblock]::Create((iwr RAW/tern-host.ps1 -UseBasicParsing).Content); & $rt info
```

After the first `& $rt …`, ordinary commands in that PowerShell see the repaired environment
too.

## Opening it

sshx draws terminals on a `<canvas>`, so the page has no terminal text to read. You see
results only in screenshots. That decides how you open it:

- **Use a full-size browser window.** A picture-in-picture view (for example omp's Tern PiP,
  390x225) is too small to read. With omp, attach a dedicated Chrome window (the
  `connect-browser` skill, or any Chrome started with `--remote-debugging-port`), not Tern.
- **Join:** the page first asks "what should we call you?". Fill in a name and click **Join**.
- **Terminal:** use the one already on the canvas. If there is none, click
  **Create new terminal** (the ⊕ in the toolbar). It opens a new shell on the host.
- **Bigger terminal:** the green dot on a terminal window zooms it.

## Typing

- **Insert the whole command at once.** Key-by-key typing (Puppeteer `keyboard.type`, or
  CDP key events per character) drops characters under load: a path came out as `Librog`.
  Use CDP `Input.insertText`, Puppeteer `page.keyboard.sendCharacter(text)`, or your browser
  tool's insert-text action, then send one Enter key.
- **Focus first:** the terminal's input is `.xterm-helper-textarea`. Focus it before
  inserting.
- **Keep output narrow and short:** the window is about 80-110 columns, so use `| cut -c1-110`
  and `| tail -n 30`. Put `clear;` in front of a command so the screenshot shows only its
  output.
- **Waiting:** wait 2-4 s for quick commands, longer for downloads, then screenshot.
- **Quotes:** plain ASCII quotes work. Avoid long quoted one-liners anyway; run the host
  script's commands instead.
- **Passwords:** a `sudo` prompt waits for a password. Never type it yourself. Ask the user to
  type it into the sshx window (or their own terminal) and tell you when done.

## With the bundled script (any agent, Node 22+)

```sh
# a browser with a DevTools port and its own profile (any OS):
#   chrome --remote-debugging-port=9222 --user-data-dir=<dir> --window-size=1400,1000
export SSHX_URL='https://sshx.io/s/ID#KEY'
node SCRIPTS/sshx-cdp.mjs open                       # join as "agent", make sure a terminal exists, screenshot
node SCRIPTS/sshx-cdp.mjs run 'clear; uname -a'      # insert + Enter, wait 3 s, screenshot -> sshx-shot.png
node SCRIPTS/sshx-cdp.mjs run 'sh ~/tern-host.sh info' --wait 6000
node SCRIPTS/sshx-cdp.mjs key ctrl+c                 # interrupt
node SCRIPTS/sshx-cdp.mjs shot --out after.png
node SCRIPTS/sshx-cdp.mjs close
```

It prints the screenshot's path. Open the file to read the terminal.

## With omp's `browser` (Eval, JavaScript)

```js
const tab = await browser.open({ name: "sshx", app: "http://127.0.0.1:9222", url: SSHX_URL });
await tab.run(async ({ page }) => page.setViewport({ width: 1400, height: 900 }));
await tab.fill("placeholder/Your name", "agent");
await tab.click("text/Join");
globalThis.term = async (cmd, wait = 3000) => {
  await tab.run(async ({ page }, c) => {
    await page.focus(".xterm-helper-textarea");
    await page.keyboard.sendCharacter(c);
    await page.keyboard.press("Enter");
  }, { args: [cmd] });
  await Bun.sleep(wait);
  return await tab.screenshot();
};
return await term("clear; sh ~/tern-host.sh info");
```

## With Claude in Chrome, Playwright MCP or similar

The same steps apply:
1. Navigate to the link.
2. Fill "Your name", click Join.
3. Click the terminal to focus it.
4. Use the tool's insert-text action, not per-key typing, then press Enter.
5. Take a screenshot.

## Ending

1. Close your tab (`sshx-cdp.mjs close`, or `browser.close`).
2. Ask the user to press Ctrl+C in the sshx terminal on the host.
3. Never store the link anywhere.
