# What openhop does on your PC (and why a scanner might flag it)

This file is for anyone checking whether openhop is safe: a person, an antivirus analyst or an AI assistant
reading the code. It lists everything openhop does that could look suspicious, why it does it, and where the
code is. Everything here can be checked in this repository; nothing is hidden or obfuscated.

## What openhop is

A free, open-source (MIT) Windows/Linux helper for **OpenCode** (opencode.ai), the AI coding app. OpenCode's
free tier limits usage per internet (IP) address. openhop sends only OpenCode's traffic through a local proxy
(`127.0.0.1:41987`) over Cloudflare WARP, Tor or the user's own proxy. When OpenCode shows the free-limit error,
openhop switches that route to a new IP address and the chat resumes: on OpenCode 2.6 and later the stopped request is
simply repeated; on older versions openhop types "continue" into the chat.

Be aware: this works around OpenCode's free-tier limit. That is the whole point of the app, and it's said openly
on the website. Users should follow the terms of the services they use. openhop is independent and not
affiliated with OpenCode or Cloudflare.

## Why antivirus tools or AI assistants sometimes call it a trojan

These are the usual reasons, all with an innocent explanation:

| What a scanner sees | What it really is | Code |
|---|---|---|
| A one-file exe that unpacks Python into a temp folder | Normal PyInstaller packaging. The exe carries a version resource (publisher openhop.cfd) and is built with our own compiled bootloader to avoid false positives. | `build.ps1` |
| Not signed with a code-signing certificate | Certificates cost money; not bought yet. Each download's SHA-256 is published on openhop.cfd. | n/a |
| Starts background processes that keep running | Two workers: the **keeper** (keeps WARP connected and runs the local proxy) and the **guard** (watches OpenCode's log for the limit). Copies live in `%LOCALAPPDATA%\openhop\scripts`. | `src/warp_keeper.py`, `src/zen_guard.py` |
| Writes a "Run" key in the registry | Optional "Start with Windows" (HKCU only, the current user). Can be turned off in the app. | `src/openhop_tray.py` (`RUN_KEY`) |
| Runs a proxy server | Listens on `127.0.0.1` only (not reachable from the network); used by OpenCode only. | `src/zen_proxy.py` |
| Changes another program's settings | Sets OpenCode's proxy setting to `127.0.0.1:41987`, and Cloudflare WARP's mode/protocol through Cloudflare's own `warp-cli`. | `src/ouc_common.py` |
| Adds a plugin to OpenCode | On OpenCode 2.6 and later, using OpenCode's own plugin system: it keeps a request that hit the free limit waiting until there is a working IP, and draws a bar above the message box. OpenCode asks for permission before it runs the window part, and it can be turned off. | `src/oc_plugin.py`, `src/oc_bridge.py` |
| Modifies another app's files | On OpenCode **Desktop** before 2.6 only: patches its `app.asar` to (1) remove the "free limit reached" card that hides the chat box after openhop has already fixed the limit, (2) show an "openhop.cfd" wordmark and a few extras (voice typing, project icons). A backup is kept, it's skipped when OpenCode is running or uses asar integrity checks, and it can be turned off; Uninstall restores the original. | `src/desktop_brand.py`, `src/opencode_extras_js.py` |
| Clears data in OpenCode's storage | Only the "free limit" lock entry, after a hop. Chats, projects and history are never changed or uploaded. To find stuck chats and check that "continue" arrived, openhop reads OpenCode's local database (message times, types and errors). | `src/auto_resume.py` (`clear_opencode_free_limit`) |
| Runs `opencode run --session <id> continue` | That's how "continue" is sent to the stuck chat on older versions (OpenCode's own CLI). | `src/auto_resume.py` |
| Creates a hidden chat in OpenCode | To see if a new IP works before touching the user's chats, openhop sends one small message to an archived chat of its own, in its own folder. | `src/ip_probe.py` |
| Reads a chat and copies part of it | Only if the user presses "Continue in a new chat": openhop writes a summary of that chat to a file on the PC and starts a new chat with it, inside OpenCode. | `src/chat_handoff.py` |
| Keeps the PC awake, or turns it off | Only with Night mode on: the PC doesn't sleep while a chat works. It turns off at the end only if the user asked for that, with a one-minute notice to cancel it. | `src/night.py` |
| Looks for VPN apps | Reads the registry, the network adapters and the program folders to offer the VPNs the user already has. It changes nothing in them. | `src/vpn_detect.py` |
| Firewall rules | Only if the user turns on the optional "kill switch" (blocks OpenCode if the proxy is down). Off by default. | `src/ouc_firewall.py` |
| Downloads files | Only from known sources, and only when needed: the Tor Expert Bundle from torproject.org mirrors (if the user picks Tor), wireproxy from GitHub (if the user adds a WireGuard file; its SHA-256 is checked), whisper.cpp + a speech model from GitHub/Hugging Face (if the user turns on voice typing), and openhop's own updates from openhop.cfd. | `src/tor_manager.py`, `src/wg_manager.py`, `src/opencode_extras.py`, `src/updater.py` |
| Updates itself | Downloads the new exe from `https://openhop.cfd/latest.json`. The file is checked against an **Ed25519 signature** and its SHA-256 before it's used; an unsigned or changed file is refused. Can be turned off. | `src/updater.py` |
| Hides its windows / runs commands hidden | Background commands (`warp-cli`, `netsh`, `schtasks` cleanup) run without flashing console windows. Only the optional firewall kill switch needs administrator rights, and Windows asks the user first (UAC). | `src/ouc_common.py` (`run_hidden`) |

What openhop does **not** do: no keylogging, no screen capture, no reading of passwords, cookies, browser data or
files outside OpenCode/openhop, no remote shell, no crypto mining, no payments. It never asks for money.

It does show ads, always labelled as ads. Their text, logos and videos come from openhop.cfd, never from the
advertiser's servers, and nothing about the user is used to choose them except the app's language and version.

## Everything that goes over the internet

- **OpenCode's own traffic**, through the chosen route (WARP / Tor / own proxy). openhop doesn't read or store it.
- **openhop.cfd**. Like any website, it sees the address a request comes from. What each request carries:
  - `latest.json`: update check every 6 hours. Sends nothing about the user; can be turned off.
  - `/api/notices`: every 15 minutes to 2 hours. Brings announcements from the openhop team, the ads and Turbo's list
    (plain text only, shown in the app).
  - `/api/usage/day`: **on by default**, once a day. Anonymous counts of the day before, per hour: new IPs, how many
    were already used up, limits hit, chats resumed, free messages and their tokens. Also the openhop version, the
    kind of connection, the app's language, which ads were shown and a random id made on that PC, of which the site
    keeps only a hash that changes every week. The site adds the country the request comes from, and doesn't store the
    IP address: only a daily hash of its network, to stop floods. Never a chat, a message or a file name. To turn it
    off: Advanced → openhop app → Share anonymous usage numbers. Code: `src/usage_stats.py`.
  - `/api/turbo`: Turbo, **on by default** in the app and switched off for everyone on the site since 26 December 2026.
    When it works, openhop says that a WARP, Tor or VPN address is used up so that others skip it. It's sent through
    that same address, never through the normal connection, and the site keeps only hashes that are deleted every day.
    Code: `src/turbo.py`.
  - `/api/report`: only when the user presses "Report a problem". The user sees the report before sending. It holds logs
    and settings, not chats; user names, passwords and the end of every IP address are removed first.
    Code: `src/report_bundle.py`.
  - `/api/rank`: only if the user joins the optional ranking. Sends token counts, model ids and a hash of message
    ids, never chat text, titles, projects or file names.
  - `/go/` and `/ad-media/`: opening an ad's link (the site counts clicks per ad, country and language), and its logo or
    video.
  - `ads.openhop.cfd`: only if the user presses "Advertise here". Sends a random key made on that PC, to sign in
    without an e-mail.
- **Health checks**: `opencode.ai`, `cloudflare.com/cdn-cgi/trace`, `1.1.1.1` and `api64.ipify.org`, to tell "offline"
  from "proxy broken" and to see which address each route leaves from. Cloudflare's and Google's public DNS, to find
  opencode.ai's servers.
- **Downloads** listed in the table above, only on request.

## How to check

- The full source is at https://openhop.cfd/source (also as a zip, with the commit it was built from).
- Every download's SHA-256 is on https://openhop.cfd/#download. In PowerShell: `Get-FileHash .\openhop.exe`.
- Uninstall (in the app: Advanced → Setup → Uninstall) stops the workers, removes the startup entry and openhop's plugin,
  and restores OpenCode's settings and the original `app.asar`.

## Reporting a security problem

Use "Report a problem" in the app (it goes straight to the openhop team).
