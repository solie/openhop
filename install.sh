#!/bin/bash
# openhop for Linux/macOS — installer (https://openhop.cfd)
#
# One shot: opencode + Cloudflare WARP (apt/dnf/pacman, whatever your distro
# speaks) in local-proxy mode + keeper + guard + lane shim + auto-resume +
# self-verify.
#
# Internal names (folders, systemd units, -hop/-doctor commands) still use the old
# "opencode-unlimited" prefix so existing installs keep working.
set -u
# macOS ships no coreutils `timeout`: drop the wrapper, curl -m stays the real limit.
command -v timeout >/dev/null 2>&1 || timeout(){ shift; "$@"; }

BRAND="opencode-unlimited"
DEST="$HOME/.local/share/$BRAND"
UNIT_KEEPER="/etc/systemd/system/${BRAND}-keeper.service"
UNIT_GUARD="$HOME/.config/systemd/user/${BRAND}-guard.service"
SHIM="$HOME/.local/bin/opencode"
SUDOERS_FILE="/etc/sudoers.d/$BRAND"
PLATFORM="$(uname -s)"
IS_MAC=0; [ "$PLATFORM" = "Darwin" ] && IS_MAC=1
KEEPER_LABEL="cfd.openhop.keeper"
GUARD_LABEL="cfd.openhop.guard"
KEEPER_PLIST="/Library/LaunchDaemons/$KEEPER_LABEL.plist"
GUARD_PLIST="$HOME/Library/LaunchAgents/$GUARD_LABEL.plist"
REPO="https://github.com/bernat-lol/openhop"
RAW="https://raw.githubusercontent.com/bernat-lol/openhop/main"   # only used by curl | bash (no local scripts/)

say(){ echo -e "  $*"; }
ok(){ echo -e "  \e[32m✓\e[0m $*"; }
bad(){ echo -e "  \e[31m✗\e[0m $*"; }
die(){ bad "$*"; exit 1; }

SRC="$(cd "$(dirname "${BASH_SOURCE[0]:-}")" 2>/dev/null && pwd)"
[ -n "$SRC" ] && [ -d "$SRC/scripts" ] || SRC=""   # piped-from-curl: fetch from github

echo ""
echo "  ==================================================="
echo "  openhop for Linux/macOS"
echo "  openhop.cfd · based on the original by Avatar (ShadowySphinX)"
echo "  ==================================================="
echo ""

# ---------------------------------------------------------------- platform
[ "$(id -u)" = 0 ] && die "run me as your normal user, not root"
command -v python3 >/dev/null 2>&1 || die "python3 required (macOS: xcode-select --install)"
command -v curl    >/dev/null 2>&1 || die "curl required"
if [ "$IS_MAC" = "1" ]; then
  command -v launchctl >/dev/null 2>&1 || die "launchctl not found — this is not a normal macOS install"
else
  command -v systemctl >/dev/null 2>&1 || die "systemd not found — on macOS run this script instead"
  systemd-run --user --scope true >/dev/null 2>&1 || die "user systemd not running (are you inside a plain docker?)"
  [ -e /dev/net/tun ] || die "/dev/net/tun missing — enable TUN in your VM/WSL settings first"
fi

# ---------------------------------------------------------------- sudo
# order: cached (sudo -n) → password prompt from your terminal (curl | bash
# has no usable stdin — rustup and homebrew solve it the same way) →
# stdin fallback for people who download the script first.
if ! sudo -n true 2>/dev/null; then
  if bash -c 'sudo -v </dev/tty' 2>/dev/null; then
    ok "sudo authenticated"
  elif [ ! -t 0 ]; then
    sudo -S -v >/dev/null 2>&1 || die "sudo failed — password came wrong from stdin"
    ok "sudo authenticated (from stdin)"
  else
    die "sudo failed — run me from a real terminal"
  fi
fi

# ---------------------------------------------------------------- distro
PKR=""
command -v apt-get >/dev/null 2>&1 && PKR=apt
[ -z "$PKR" ] && command -v dnf >/dev/null 2>&1 && PKR=dnf
[ -z "$PKR" ] && command -v pacman >/dev/null 2>&1 && PKR=pacman
[ -z "$PKR" ] && command -v nix-env >/dev/null 2>&1 && PKR=nix
[ -z "$PKR" ] && command -v zypper >/dev/null 2>&1 && PKR=zypper

# If warp-cli is already present, we do not require a known package manager!
if [ "$IS_MAC" = "0" ] && ! command -v warp-cli >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/warp-cli" ] && [ -z "$PKR" ]; then
  die "no supported package manager found (apt/dnf/pacman/nix/zypper) — please install cloudflare-warp for your distro first, then re-run this script."
fi

# ---------------------------------------------------------------- opencode CLI
OC_REAL=""
if [ -x "$HOME/.opencode/bin/opencode" ]; then
  OC_REAL="$HOME/.opencode/bin/opencode"
elif command -v opencode >/dev/null 2>&1; then
  OC_REAL="$(command -v opencode)"
fi
if [ -z "$OC_REAL" ]; then
  say "opencode CLI not found — installing (official installer)"
  if curl -fsSL https://opencode.ai/install 2>/dev/null | bash >/dev/null 2>&1; then
    [ -x "$HOME/.opencode/bin/opencode" ] && OC_REAL="$HOME/.opencode/bin/opencode"
  fi
  [ -n "$OC_REAL" ] || die "opencode install failed — do it yourself: https://opencode.ai/install"
  ok "opencode installed"
else
  ok "opencode found: $OC_REAL"
fi

# ---------------------------------------------------------------- warp-cli
WARP=""
if command -v warp-cli >/dev/null 2>&1; then
  WARP="$(command -v warp-cli)"
elif [ -x "$HOME/.local/bin/warp-cli" ]; then
  WARP="$HOME/.local/bin/warp-cli"
elif [ -x "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli" ]; then
  WARP="/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"
fi
if [ -z "$WARP" ] && [ "$IS_MAC" = "1" ]; then
  say "warp-cli not found — installing the Cloudflare WARP app"
  if command -v brew >/dev/null 2>&1; then
    brew install --cask cloudflare-warp >/dev/null 2>&1 || true
  fi
  [ -x "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli" ] \
    && WARP="/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"
fi
if [ -z "$WARP" ] && [ "$IS_MAC" = "1" ]; then
  die "Cloudflare WARP is not installed — get it from https://one.one.one.one/ (or: brew install --cask cloudflare-warp), then re-run this script."
fi
if [ -z "$WARP" ]; then
  say "warp-cli not found — installing cloudflare warp client"
  case "$PKR" in
    apt)
      sudo apt-get update -qq >/dev/null 2>&1
      sudo apt-get install -y -qq curl gpg lsb-release >/dev/null 2>&1
      curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg \
        | sudo gpg --yes --dearmor -o /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg >/dev/null 2>&1
      echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ $(lsb_release -cs) main" \
        | sudo tee /etc/apt/sources.list.d/cloudflare-client.list >/dev/null
      sudo apt-get update -qq >/dev/null 2>&1
      sudo apt-get install -y -qq cloudflare-warp >/dev/null 2>&1
      ;;
    dnf)
      # cloudflare doesn't ship official dnf repo bins for every fedora release;
      # the defvd route is their rpm. fall back to it.
      sudo dnf -y install gpg >/dev/null 2>&1
      REL=$(curl -fsSL https://api.github.com/repos/cloudflare-warp/cloudflare-warp-rpm/releases/latest 2>/dev/null \
        | python3 -c "import json,sys
try:
    a=json.load(sys.stdin)['assets']
    print(next(x['browser_download_url'] for x in a if 'x86_64.rpm' in x['name']))
except Exception:
    print('')" 2>/dev/null)
      if [ -n "$REL" ]; then
        curl -fsSL "$REL" -o /tmp/warp-install.rpm && sudo dnf -y install /tmp/warp-install.rpm >/dev/null 2>&1 && rm -f /tmp/warp-install.rpm
      else
        sudo dnf -y install cloudflare-warp >/dev/null 2>&1
      fi
      ;;
    pacman)
      if command -v yay >/dev/null 2>&1; then
        yay -S --noconfirm cloudflare-warp-bin >/dev/null 2>&1
      elif command -v paru >/dev/null 2>&1; then
        paru -S --noconfirm cloudflare-warp-bin >/dev/null 2>&1
      else
        die "arch needs yay or paru for cloudflare-warp-bin — install either, re-run me"
      fi
      ;;
    nix)
      if command -v nix-env >/dev/null 2>&1; then
        nix-env -iA nixpkgs.cloudflare-warp >/dev/null 2>&1 || die "NixOS: please add services.cloudflare-warp.enable = true to your configuration.nix or run 'nix-env -iA nixpkgs.cloudflare-warp'"
      fi
      ;;
    zypper)
      sudo zypper install -y cloudflare-warp >/dev/null 2>&1 || die "openSUSE: install cloudflare-warp from official repo"
      ;;
  esac
  command -v warp-cli >/dev/null 2>&1 && WARP="$(command -v warp-cli)"
  [ -n "$WARP" ] || die "warp-cli install failed — see https://pkg.cloudflareclient.com/"
  ok "cloudflare warp installed"
else
  ok "warp-cli found: $WARP"
fi

# warp-cli callers: some boxes wrap warp-cli with a shim that already passes
# --accept-tos, and passing it twice makes the CLI die. so: try with the
# flag first (fresh installs need it), fall back to without (shimmed boxes).
sw(){  sudo -n "$WARP" --accept-tos "$@" >/dev/null 2>&1 && return 0; sudo -n "$WARP" "$@" >/dev/null 2>&1; }
swo(){ sudo -n "$WARP" --accept-tos "$@" 2>/dev/null && return 0; sudo -n "$WARP" "$@" 2>/dev/null; }

# ---------------------------------------------------------------- scripts
mkdir -p "$DEST/scripts" "$HOME/.local/bin"
if [ -n "$SRC" ]; then
  cp "$SRC/scripts/"*.sh "$DEST/scripts/"
else
  say "fetching scripts from github"
  for f in warp-keeper.sh zen-lane.sh zen-guard.sh zen-hop.sh doctor.sh; do
    curl -fsSL "$RAW/scripts/$f" -o "$DEST/scripts/$f" || die "could not fetch $f"
  done
fi
chmod +x "$DEST/scripts/"*.sh

# scripts pick the warp binary themselves (OUC_WARP_BIN env if the service
# provides one, else standard paths). no baking — sed-editing scripts after
# download is how you ship a broken script.
# hop + doctor on PATH
ln -sf "$DEST/scripts/zen-hop.sh" "$HOME/.local/bin/${BRAND}-hop"
ln -sf "$DEST/scripts/doctor.sh"  "$HOME/.local/bin/${BRAND}-doctor"
ok "scripts in $DEST"

# ---------------------------------------------------------------- sudoers (warp-cli for the unattended guard, read-only iptables
# verification for the doctor). the iptables entries are exact-args matches —
# list-only, sudoers will not accept anything else from that rule.
WARP_SUDOERS="$WARP"
case "$WARP_SUDOERS" in *" "*) WARP_SUDOERS="\"$WARP_SUDOERS\"" ;; esac
if [ "$IS_MAC" = "1" ]; then
  SUDOERS_NEED="$USER ALL=(root) NOPASSWD: $WARP_SUDOERS, /bin/launchctl kill SIGSTOP system/$KEEPER_LABEL, /bin/launchctl kill SIGCONT system/$KEEPER_LABEL, /bin/launchctl kickstart system/$KEEPER_LABEL"
else
  SUDOERS_NEED="$USER ALL=(root) NOPASSWD: $WARP, /usr/sbin/iptables -nL OUC_LEAKGUARD, /usr/sbin/ip6tables -nL OUC_LEAKGUARD"
fi
SUDOERS_NOW="$(sudo -n cat "$SUDOERS_FILE" 2>/dev/null || echo '')"
if [ "$SUDOERS_NOW" != "$SUDOERS_NEED" ]; then
  say "sudoers: passwordless warp-cli + read-only kill-switch verify"
  printf '%s\n' "$SUDOERS_NEED" | sudo tee "$SUDOERS_FILE" >/dev/null
  sudo chmod 440 "$SUDOERS_FILE"
  sudo visudo -c >/dev/null 2>&1 || { sudo rm -f "$SUDOERS_FILE"; die "sudoers rejected — this should never happen"; }
fi
sw status || die "passwordless warp-cli did not work — check $SUDOERS_FILE"
ok "passwordless warp-cli works"

# ---------------------------------------------------------------- warp: register + isolated proxy mode + connect
say "registering warp + isolated proxy up"
sw registration new >/dev/null 2>&1   # already-registered boxes just error, fine

# Detect VPS or SSH session to protect remote connectivity
IS_VPS=0
if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ] || [ -n "${SSH_CONNECTION:-}" ] || [ -f /etc/cloud/cloud.cfg ] || [ -d /var/lib/cloud ]; then
  IS_VPS=1
  touch "$DEST/vps.flag" 2>/dev/null || true
  sudo touch /etc/opencode-unlimited-vps.flag 2>/dev/null || true
  say "VPS / SSH environment detected: enforcing isolated proxy mode (port 40000) to protect SSH access"
fi

sw mode proxy
sw proxy port 40000
sw connect
CONNECTED=0
for i in $(seq 1 10); do
  sleep 3
  swo status | head -1 | grep -q Connected && { CONNECTED=1; break; }
done
[ "$CONNECTED" = 1 ] \
  && ok "warp tunnel: connected (isolated proxy mode on port 40000)" \
  || say "warp not up yet — the keeper will keep retrying every 45s"

# ---------------------------------------------------------------- background services
if [ "$IS_MAC" = "1" ]; then
  # launchd: keeper is a root LaunchDaemon, guard is a per-user LaunchAgent.
  # Both run the python workers the app uses (src/*.py), so the app recognises the jobs it finds.
  mkdir -p "$HOME/Library/LaunchAgents" "$DEST/keeper" "$DEST/guard" "$DEST/logs"
  PYWORK="$DEST/scripts"
  if [ -n "$SRC" ] && [ -d "$SRC/src" ]; then
    cp "$SRC/src/"*.py "$PYWORK/" || die "could not copy the worker scripts"
  fi
  [ -f "$PYWORK/warp_keeper.py" ] \
    || die "worker scripts missing in $PYWORK — install from a clone (the one-file curl install has no python workers yet)"
  PY="$(command -v python3)"

  cat > /tmp/ouc-keeper.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$KEEPER_LABEL</string>
  <key>ProgramArguments</key><array><string>$PY</string><string>$PYWORK/warp_keeper.py</string></array>
  <key>WorkingDirectory</key><string>$PYWORK</string>
  <key>EnvironmentVariables</key><dict><key>OUC_WARP_BIN</key><string>$WARP</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$DEST/logs/keeper.out</string>
  <key>StandardErrorPath</key><string>$DEST/logs/keeper.err</string>
</dict></plist>
EOF

  cat > /tmp/ouc-guard.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$GUARD_LABEL</string>
  <key>ProgramArguments</key><array><string>$PY</string><string>$PYWORK/zen_guard.py</string></array>
  <key>WorkingDirectory</key><string>$PYWORK</string>
  <key>EnvironmentVariables</key><dict>
    <key>OUC_KEEPER_UNIT</key><string>$KEEPER_LABEL</string>
    <key>OUC_WARP_BIN</key><string>$WARP</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>15</integer>
  <key>StandardOutPath</key><string>$DEST/logs/guard.out</string>
  <key>StandardErrorPath</key><string>$DEST/logs/guard.err</string>
</dict></plist>
EOF

  sudo install -m 644 /tmp/ouc-keeper.plist "$KEEPER_PLIST"
  install -m 644 /tmp/ouc-guard.plist "$GUARD_PLIST"
  rm -f /tmp/ouc-keeper.plist /tmp/ouc-guard.plist
  sudo launchctl bootout "system/$KEEPER_LABEL" >/dev/null 2>&1 || true
  sudo launchctl bootstrap system "$KEEPER_PLIST" >/dev/null 2>&1
  sudo launchctl kickstart -k "system/$KEEPER_LABEL" >/dev/null 2>&1 || true
  launchctl bootout "gui/$(id -u)/$GUARD_LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$GUARD_PLIST" >/dev/null 2>&1
  launchctl kickstart -k "gui/$(id -u)/$GUARD_LABEL" >/dev/null 2>&1 || true

  launchctl print "system/$KEEPER_LABEL" >/dev/null 2>&1 \
    && ok "keeper service (root, launchd): running" \
    || die "keeper did not start — check: sudo launchctl print system/$KEEPER_LABEL"
  launchctl print "gui/$(id -u)/$GUARD_LABEL" >/dev/null 2>&1 \
    && ok "zen-guard service (user, launchd): running" \
    || die "guard did not start — check: launchctl print gui/$(id -u)/$GUARD_LABEL"
else
# ---------------------------------------------------------------- keeper (root service)
cat > /tmp/ouc-keeper-unit <<EOF
[Unit]
Description=openhop — warp keeper (tunnel enforce + kill-switch)
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/bin/bash $DEST/scripts/warp-keeper.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
sudo install -m 755 "$DEST/scripts/warp-keeper.sh" /usr/local/bin/${BRAND}-keeper
sudo install -m 644 /tmp/ouc-keeper-unit "$UNIT_KEEPER"
sudo systemctl daemon-reload
sudo systemctl enable --now ${BRAND}-keeper >/dev/null 2>&1
systemctl is-active ${BRAND}-keeper 2>/dev/null | grep -q active \
  && ok "keeper service (root): running" \
  || die "keeper did not start — check: systemctl status ${BRAND}-keeper"

# ---------------------------------------------------------------- guard (user service)
mkdir -p "$HOME/.config/systemd/user"
cat > "$UNIT_GUARD" <<EOF
[Unit]
Description=openhop — zen guard (wall watcher, auto /64 rotation)
After=network-online.target

[Service]
Environment=OUC_KEEPER_UNIT=${BRAND}-keeper
Environment=OUC_WARP_BIN=$WARP
ExecStart=/bin/bash $DEST/scripts/zen-guard.sh
Restart=always
RestartSec=15

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now ${BRAND}-guard >/dev/null 2>&1
systemctl --user is-active ${BRAND}-guard 2>/dev/null | grep -q active \
  && ok "zen-guard service (user): running" \
  || die "guard did not start — check: systemctl --user status ${BRAND}-guard"
fi

# ---------------------------------------------------------------- TUI shim (the lane)
if [ "$OC_REAL" = "$SHIM" ]; then
  cp "$SHIM" "$DEST/real-opencode" && OC_REAL="$DEST/real-opencode"
fi
printf '#!/usr/bin/env bash\nexport OUC_REAL_BIN="%s"\nexec bash "%s/scripts/zen-lane.sh" "$@"\n' "$OC_REAL" "$DEST" > "$SHIM"
chmod +x "$SHIM"
ok "opencode entry → lane (fresh edge + /64 per launch)"

# ---------------------------------------------------------------- verify end to end (the installer doesn't lie)
say "checking that OpenCode's traffic leaves through WARP…"
# The lane points OpenCode at WARP's local port as an HTTP proxy, so check exactly that path.
# (Your normal internet stays direct in proxy mode: a direct check would say warp=off and mean nothing.)
CF_TRACE=$(timeout 12 curl -x http://127.0.0.1:40000 -s -m 10 https://cloudflare.com/cdn-cgi/trace 2>/dev/null || true)
V6=$(echo "$CF_TRACE" | grep "^ip=" | cut -d= -f2)
WARP_STATUS=$(echo "$CF_TRACE" | grep "^warp=" | cut -d= -f2)
if [ -z "$V6" ]; then
  # older WARP clients: SOCKS only on that port — then OpenCode can't use it directly
  CF_TRACE=$(timeout 12 curl -x socks5h://127.0.0.1:40000 -s -m 10 https://cloudflare.com/cdn-cgi/trace 2>/dev/null || true)
  V6=$(echo "$CF_TRACE" | grep "^ip=" | cut -d= -f2)
  WARP_STATUS=$(echo "$CF_TRACE" | grep "^warp=" | cut -d= -f2)
  [ -n "$V6" ] && bad "your WARP client only offers a SOCKS proxy — update cloudflare-warp, then run ${BRAND}-doctor"
fi

if [ "$WARP_STATUS" = "on" ] || [ "$WARP_STATUS" = "plus" ]; then
  ok "egress is cloudflare (warp verified): $V6"
elif [ -n "$V6" ]; then
  FIRST=$(echo "$V6" | cut -d: -f1-4)
  case "$V6" in
    2606:*|2a09:*|104.28.*|8.29.*) ok "egress is cloudflare (warp): $V6" ;;
    *) bad "egress is not warp yet — keeper is still setting up, give it a minute then run ${BRAND}-doctor" ;;
  esac
else
  bad "egress is not warp yet — keeper is still setting up, give it a minute then run ${BRAND}-doctor"
fi

if [ "$IS_MAC" = "1" ]; then
  # macOS terminals start zsh: add ~/.local/bin once, inside a marked block.
  ZSHRC="$HOME/.zshrc"
  if ! grep -q "# >>> openhop >>>" "$ZSHRC" 2>/dev/null; then
    printf '\n# >>> openhop >>>\nexport PATH="$HOME/.local/bin:$PATH"\n# <<< openhop <<<\n' >> "$ZSHRC"
  fi
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ok "PATH has ~/.local/bin" ;;
    *) say "open a new terminal (or run: source ~/.zshrc) to get the opencode entry" ;;
  esac
else
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ok "PATH has ~/.local/bin" ;;
    *) say "add this to your ~/.bashrc, then reopen the terminal:"
       say "    export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
  esac
fi

echo ""
ok "DONE. close & reopen your terminal, then just run:  opencode"
say "first launch: opencode sets up its device identity — if it asks to login, do it once (free)"
echo ""
say "free limit while you work? zen-guard gets a new IP and sends 'continue' to the chat by itself."
say "health check any time:  ${BRAND}-doctor   ·   fresh identity now:  ${BRAND}-hop"
echo ""
