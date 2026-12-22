#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi

# 1. System build tools, mold linker, Wayland/xkbcommon, and Mesa software Vulkan/EGL
#    (for headless `tern shot` and `stencil-gfx` / text tests).
APT_PACKAGES=(
  build-essential
  pkg-config
  cmake
  git
  curl
  ca-certificates
  jq
  mold
  libwayland-client0
  libwayland-cursor0
  libxkbcommon0
  xkb-data
  mesa-vulkan-drivers
  libvulkan1
  libegl1
  libegl-mesa0
  libgl1-mesa-dri
  fonts-dejavu-core
)

if command -v apt-get >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
  missing=()
  for pkg in "${APT_PACKAGES[@]}"; do
    dpkg-query -W -f='${Status}\n' "$pkg" 2>/dev/null | grep -qx 'install ok installed' || missing+=("$pkg")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
    $SUDO rm -rf /var/lib/apt/lists/*
  fi
fi

# 2. Enable mold via COMPILER_PATH (matches CI without changing RUSTFLAGS or Cargo cache keys).
if [ -x /usr/libexec/mold/ld ]; then
  MOLD_DIR="/usr/libexec/mold"
else
  MOLD_DIR="$HOME/.local/mold-bin"
  mkdir -p "$MOLD_DIR"
  ln -sfn "$(command -v mold)" "$MOLD_DIR/ld"
fi

# 3. Strip Ubuntu's non-interactive early-return guard from ~/.bashrc and persist
#    PATH, BUN_INSTALL, and COMPILER_PATH for both interactive and non-interactive shells.
touch "$HOME/.bashrc" "$HOME/.profile"
sed -i '/case \$- in/,/esac/d' "$HOME/.bashrc" 2>/dev/null || true

ENV_LINE='export BUN_INSTALL="$HOME/.bun" PATH="$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/.local/bin:$PATH" COMPILER_PATH="'"$MOLD_DIR"'"'
for rc in "$HOME/.bashrc" "$HOME/.profile"; do
  grep -qxF "$ENV_LINE" "$rc" || echo "$ENV_LINE" >> "$rc"
done

export BUN_INSTALL="$HOME/.bun"
export PATH="$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/.local/bin:$PATH"
export COMPILER_PATH="$MOLD_DIR"

# 4. Install rustup, Bun (>= 1.4.0 for bun.lock v2), uv, pinned Rust toolchain, just, and cargo-nextest.
if ! command -v rustup >/dev/null 2>&1; then
  curl -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal --default-toolchain none
  hash -r
fi

bun_ok() {
  command -v bun >/dev/null 2>&1 || return 1
  local ver
  ver=$(bun --version 2>/dev/null || echo "0.0.0")
  [ "$(printf '%s\n%s\n' "1.4.0" "$ver" | sort -V | head -n 1)" = "1.4.0" ]
}
if ! bun_ok; then
  curl -fsSL https://bun.sh/install | BUN_INSTALL="$HOME/.bun" bash
  hash -r
fi

if ! command -v uv >/dev/null 2>&1; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
  hash -r
fi

cd "$REPO_ROOT"

# Install the pinned nightly toolchain and targets from rust-toolchain.toml.
rustup show active-toolchain >/dev/null 2>&1 || rustup toolchain install

if ! command -v just >/dev/null 2>&1 || ! command -v cargo-nextest >/dev/null 2>&1; then
  if ! command -v cargo-binstall >/dev/null 2>&1; then
    curl -L --proto '=https' --tlsv1.2 -sSf \
      https://raw.githubusercontent.com/cargo-bins/cargo-binstall/main/install-from-binstall-release.sh | bash
    hash -r
  fi
  cargo binstall -y just cargo-nextest
  hash -r
fi

# 5. Install JS workspace dependencies and fetch CDN test assets.
if [ -f package.json ]; then
  bun install --frozen-lockfile
fi

if [ -f tools/assets/assets.py ]; then
  python3 tools/assets/assets.py fetch lib app tools/oracle/native
fi
