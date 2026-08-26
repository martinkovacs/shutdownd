#!/usr/bin/env bash
set -euo pipefail

NAME=shutdownd
BIN_DST="/usr/local/bin/${NAME}"
UNIT="/etc/systemd/system/${NAME}.service"

cd "$(dirname "$(readlink -f "$0")")"

if [[ $EUID -ne 0 ]]; then
    echo "Run as root: sudo $0" >&2
    exit 1
fi

if [[ ! -f Cargo.toml ]]; then
    echo "No Cargo.toml here ($(pwd)) — is this the project root?" >&2
    exit 1
fi

BUILD_USER="${SUDO_USER:-}"
if [[ -z "$BUILD_USER" || "$BUILD_USER" == "root" ]]; then
    echo "Could not determine the non-root user (use 'sudo $0', not a root shell)." >&2
    exit 1
fi
USER_HOME="$(getent passwd "$BUILD_USER" | cut -d: -f6)"

# Run a command as the invoking user with ~/.cargo/bin on PATH.
# sudo's secure_path would otherwise hide rustup's shims.
as_user() {
    sudo -u "$BUILD_USER" \
        env HOME="$USER_HOME" \
            PATH="${USER_HOME}/.cargo/bin:/usr/local/bin:/usr/bin:/bin" \
            "$@"
}

# --- Build prerequisites ----------------------------------------------

need_pkgs=()
command -v cc >/dev/null   || need_pkgs+=(cc)
command -v curl >/dev/null || need_pkgs+=(curl)

if (( ${#need_pkgs[@]} )); then
    echo "Missing: ${need_pkgs[*]}"
    if command -v pacman >/dev/null; then
        pacman -S --needed --noconfirm gcc curl
    elif command -v apt-get >/dev/null; then
        apt-get update && apt-get install -y build-essential curl
    else
        echo "Install a C compiler and curl, then rerun." >&2
        exit 1
    fi
fi

# --- Rust toolchain ---------------------------------------------------

if ! as_user sh -c 'command -v rustup >/dev/null || command -v cargo >/dev/null'; then
    echo "Rust not found. Installing rustup for ${BUILD_USER}..."
    as_user sh -c \
        "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path"
fi

# rustup can be present with no toolchain selected — cargo then fails
# with 'no default toolchain configured'.
if as_user sh -c 'command -v rustup >/dev/null'; then
    if ! as_user rustup show active-toolchain >/dev/null 2>&1; then
        echo "No default toolchain set. Installing stable..."
        as_user rustup default stable
    fi
fi

if ! as_user sh -c 'command -v cargo >/dev/null'; then
    echo "cargo still not available after setup — install Rust manually and rerun." >&2
    exit 1
fi

echo "Using $(as_user rustc --version)"

# --- Build ------------------------------------------------------------

echo "Building as ${BUILD_USER}..."
as_user cargo build --release

BIN_SRC="target/release/${NAME}"
if [[ ! -f "$BIN_SRC" ]]; then
    echo "Build finished but '${BIN_SRC}' is missing — check the name in Cargo.toml." >&2
    exit 1
fi

# --- Install ----------------------------------------------------------

# Overwriting a running executable fails with ETXTBSY.
if systemctl is-active --quiet "$NAME"; then
    echo "Stopping running ${NAME}..."
    systemctl stop "$NAME"
fi

echo "Installing binary -> ${BIN_DST}"
install -m 755 -o root -g root "$BIN_SRC" "$BIN_DST"

echo "Writing unit -> ${UNIT}"
cat > "$UNIT" <<EOF
[Unit]
Description=Remote shutdown endpoint
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
ExecStart=${BIN_DST}
Restart=always
RestartSec=2

ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
MemoryMax=16M
TasksMax=16

[Install]
WantedBy=multi-user.target
EOF

chmod 644 "$UNIT"

systemctl daemon-reload
systemctl enable --now "$NAME"

echo
systemctl --no-pager --lines=0 status "$NAME" || true
echo
echo "Done. Test with: curl -i localhost:8080/check"
