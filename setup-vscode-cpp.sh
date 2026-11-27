#!/usr/bin/env bash
# setup-vscode-cpp.sh
# Installs VS Code (Microsoft build), clang/clangd/gdb, the Microsoft C++
# extension pack, and disables VS Code telemetry. Safe to re-run: every step
# checks whether it is already done and reports it.
#
# Usage: ./setup-vscode-cpp.sh   (run as a normal user, sudo is used when needed)

set -euo pipefail

log()  { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[✓]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[✗]\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] && die "Run as a normal user, not root. The script calls sudo itself."
command -v sudo >/dev/null || die "sudo is required."

# ---------- distro detection ----------
[[ -r /etc/os-release ]] || die "Can't read /etc/os-release, unknown distro."
# shellcheck disable=SC1091
. /etc/os-release
ID_ALL=" ${ID:-} ${ID_LIKE:-} "
case "$ID_ALL" in
  *" debian "*|*" ubuntu "*)                          FAMILY=debian ;;
  *" fedora "*|*" rhel "*|*" centos "*)               FAMILY=redhat ;;
  *" suse "*|*" opensuse "*)                          FAMILY=suse   ;;
  *" arch "*)                                         FAMILY=arch   ;;
  *)                                                  FAMILY=unknown ;;
esac
log "Detected distro: ${PRETTY_NAME:-$ID} (family: $FAMILY)"

case "$(uname -m)" in
  x86_64)        TARBALL_OS=linux-x64   ;;
  aarch64|arm64) TARBALL_OS=linux-arm64 ;;
  armv7l)        TARBALL_OS=linux-armhf ;;
  *) die "Unsupported architecture: $(uname -m)" ;;
esac

MS_KEY_URL="https://packages.microsoft.com/keys/microsoft.asc"

# ---------- VS Code ----------
code_installed() { command -v code >/dev/null 2>&1; }

install_code_tarball() {
  warn "Using the official tarball (installs to /opt/vscode, no auto-updates)."
  command -v curl >/dev/null || die "curl is required for the tarball install."
  local tmp; tmp="$(mktemp -d)"
  curl -fL "https://code.visualstudio.com/sha/download?build=stable&os=${TARBALL_OS}" -o "$tmp/vscode.tar.gz"
  sudo rm -rf /opt/vscode
  sudo mkdir -p /opt/vscode
  sudo tar -xzf "$tmp/vscode.tar.gz" -C /opt/vscode --strip-components=1
  sudo ln -sf /opt/vscode/bin/code /usr/local/bin/code
  sudo tee /usr/share/applications/code.desktop >/dev/null <<'EOF'
[Desktop Entry]
Name=Visual Studio Code
Comment=Code Editing. Redefined.
Exec=/opt/vscode/code --no-sandbox %F
Icon=/opt/vscode/resources/app/resources/linux/code.png
Type=Application
Categories=Utility;TextEditor;Development;IDE;
StartupNotify=true
EOF
  rm -rf "$tmp"
}

install_code() {
  case "$FAMILY" in
    debian)
      sudo apt-get update -y
      sudo apt-get install -y wget gpg apt-transport-https ca-certificates
      wget -qO- "$MS_KEY_URL" | gpg --dearmor | sudo tee /usr/share/keyrings/microsoft.gpg >/dev/null
      echo "deb [arch=amd64,arm64,armhf signed-by=/usr/share/keyrings/microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
        | sudo tee /etc/apt/sources.list.d/vscode.list >/dev/null
      # stop the deb's postinst from adding a duplicate repo entry
      echo "code code/add-microsoft-repo boolean false" | sudo debconf-set-selections || true
      sudo apt-get update -y
      sudo apt-get install -y code
      ;;
    redhat)
      sudo rpm --import "$MS_KEY_URL"
      printf '[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\nautorefresh=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=%s\n' "$MS_KEY_URL" \
        | sudo tee /etc/yum.repos.d/vscode.repo >/dev/null
      if command -v dnf >/dev/null; then sudo dnf install -y code; else sudo yum install -y code; fi
      ;;
    suse)
      sudo rpm --import "$MS_KEY_URL"
      printf '[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=%s\n' "$MS_KEY_URL" \
        | sudo tee /etc/zypp/repos.d/vscode.repo >/dev/null
      sudo zypper --non-interactive --gpg-auto-import-keys refresh
      sudo zypper --non-interactive install code
      ;;
    arch|unknown)
      install_code_tarball
      ;;
  esac
}

if code_installed; then
  ok "VS Code already installed ($(code --version 2>/dev/null | head -n1))"
else
  log "Installing VS Code..."
  install_code
  code_installed || die "VS Code install finished but 'code' is not on PATH."
  ok "VS Code installed"
fi

# ---------- clang / clangd / gdb ----------
install_toolchain() {
  case "$FAMILY" in
    debian)
      sudo apt-get update -y
      sudo apt-get install -y clang gdb
      if ! command -v clangd >/dev/null; then
        if ! sudo apt-get install -y clangd; then
          # older releases ship versioned packages (clangd-14, etc.)
          for v in 20 19 18 17 16 15 14 13 12; do
            if apt-cache show "clangd-$v" >/dev/null 2>&1; then
              sudo apt-get install -y "clangd-$v"
              sudo update-alternatives --install /usr/local/bin/clangd clangd "/usr/bin/clangd-$v" 100
              break
            fi
          done
        fi
      fi
      ;;
    redhat)
      if command -v dnf >/dev/null; then
        sudo dnf install -y clang clang-tools-extra gdb
      else
        sudo yum install -y clang clang-tools-extra gdb
      fi
      ;;
    suse)
      sudo zypper --non-interactive install clang clang-tools gdb
      ;;
    arch)
      sudo pacman -S --needed --noconfirm clang gdb   # clangd is part of the clang package
      ;;
    unknown)
      warn "Unknown distro: install clang, clangd and gdb with your package manager."
      return 0
      ;;
  esac
}

missing=()
for t in clang clangd gdb; do command -v "$t" >/dev/null || missing+=("$t"); done
if [[ ${#missing[@]} -eq 0 ]]; then
  ok "clang, clangd and gdb already installed"
else
  log "Installing toolchain (missing: ${missing[*]})..."
  install_toolchain
  for t in clang clangd gdb; do
    command -v "$t" >/dev/null && ok "$t installed" || warn "$t still missing, install it manually"
  done
fi

# ---------- Microsoft C++ extension pack ----------
EXT="ms-vscode.cpptools-extension-pack"
if code --list-extensions 2>/dev/null | grep -qix "$EXT"; then
  ok "Extension pack already installed ($EXT)"
else
  log "Installing $EXT..."
  code --install-extension "$EXT" --force
  ok "Extension pack installed"
fi

# ---------- disable telemetry ----------
SETTINGS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/Code/User"
SETTINGS="$SETTINGS_DIR/settings.json"
mkdir -p "$SETTINGS_DIR"

write_new_settings() {
  cat > "$SETTINGS" <<'EOF'
{
    "telemetry.telemetryLevel": "off",
    "workbench.enableExperiments": false,
    "workbench.settings.enableNaturalLanguageSearch": false,
    "npm.fetchOnlinePackageInfo": false
}
EOF
}

if [[ ! -s "$SETTINGS" ]]; then
  write_new_settings
  ok "Telemetry disabled (created $SETTINGS)"
elif command -v python3 >/dev/null; then
  rc=0
  python3 - "$SETTINGS" <<'PY' || rc=$?
import json, shutil, sys
p = sys.argv[1]
want = {
    "telemetry.telemetryLevel": "off",
    "workbench.enableExperiments": False,
    "workbench.settings.enableNaturalLanguageSearch": False,
    "npm.fetchOnlinePackageInfo": False,
}
try:
    with open(p) as f:
        data = json.load(f)
except Exception:
    sys.exit(2)          # has comments / trailing commas, can't safely edit
changed = {k: v for k, v in want.items() if data.get(k) != v}
if not changed:
    sys.exit(10)         # already configured
shutil.copy(p, p + ".bak")
data.update(changed)
with open(p, "w") as f:
    json.dump(data, f, indent=4)
    f.write("\n")
PY
  case $rc in
    0)  ok "Telemetry disabled (backup: $SETTINGS.bak)" ;;
    10) ok "Telemetry already disabled" ;;
    2)  warn "$SETTINGS contains comments, so I didn't touch it. Add this manually:"
        printf '    "telemetry.telemetryLevel": "off",\n    "workbench.enableExperiments": false,\n    "workbench.settings.enableNaturalLanguageSearch": false,\n    "npm.fetchOnlinePackageInfo": false\n' ;;
    *)  warn "Couldn't update settings.json (exit $rc)" ;;
  esac
else
  warn "python3 not found and settings.json exists. Set \"telemetry.telemetryLevel\": \"off\" manually."
fi

echo
ok "All done. Launch with: code"
