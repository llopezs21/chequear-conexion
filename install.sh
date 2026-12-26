#!/usr/bin/env bash
set -euo pipefail

echo "========================================================================="
echo "  INSTALADOR DE CHEQUEAR CONEXION (Linux / macOS)"
echo "========================================================================="

# 1. Verificar Sistema Operativo
echo ""
echo "[1/4] Verificando sistema operativo..."
OS_NAME="$(uname -s)"
OS_ARCH="$(uname -m)"

case "$OS_NAME" in
  Linux)
    if [[ -f /etc/os-release ]]; then
      # shellcheck disable=SC1091
      . /etc/os-release
      echo "  Sistema Operativo : ${PRETTY_NAME:-Linux} (${OS_ARCH})"
    else
      echo "  Sistema Operativo : Linux (${OS_ARCH})"
    fi
    ;;
  Darwin)
    echo "  Sistema Operativo : macOS $(sw_vers -productVersion 2>/dev/null || echo "") (${OS_ARCH})"
    ;;
  MINGW*|MSYS*|CYGWIN*)
    echo "ERROR: Detectado Windows ($OS_NAME). Ejecuta 'install.cmd' o '.\\install.ps1'."
    exit 1
    ;;
  *)
    echo "ERROR: Sistema operativo no soportado: $OS_NAME"
    exit 1
    ;;
esac

# 2. Verificar e instalar requisitos
echo ""
echo "[2/4] Verificando requisitos (ping, curl, iperf3, python3/jq)..."

install_pkg() {
  local pkg="$1"
  if [[ "$OS_NAME" == "Darwin" ]]; then
    if command -v brew >/dev/null 2>&1; then
      brew install "$pkg"
    else
      echo "ERROR: Homebrew no esta instalado. Instala '$pkg' manualmente."
      return 1
    fi
  elif command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update && sudo apt-get install -y "$pkg"
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y "$pkg"
  elif command -v yum >/dev/null 2>&1; then
    sudo yum install -y "$pkg"
  elif command -v pacman >/dev/null 2>&1; then
    sudo pacman -S --noconfirm "$pkg"
  elif command -v zypper >/dev/null 2>&1; then
    sudo zypper install -y "$pkg"
  else
    echo "ERROR: No se detecto gestor de paquetes compatible. Instala '$pkg' manualmente."
    return 1
  fi
}

for req in ping curl iperf3; do
  if command -v "$req" >/dev/null 2>&1; then
    echo "  [OK] $req encontrado: $(command -v "$req")"
  else
    echo "  [!] $req no encontrado. Instalando..."
    if [[ "$req" == "ping" ]]; then
      install_pkg iputils-ping || install_pkg iputils
    else
      install_pkg "$req"
    fi
  fi
done

if command -v python3 >/dev/null 2>&1; then
  echo "  [OK] python3 encontrado: $(command -v python3)"
elif command -v jq >/dev/null 2>&1; then
  echo "  [OK] jq encontrado: $(command -v jq)"
else
  echo "  [!] Ni python3 ni jq encontrados. Instalando jq..."
  install_pkg jq
fi

# 3. Instalar comando chequearconexion
echo ""
echo "[3/4] Instalando 'chequearconexion'..."
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_BIN_DIR="${HOME}/.local/bin"
mkdir -p "$TARGET_BIN_DIR"
cp "${SCRIPT_DIR}/chequearconexion.sh" "${TARGET_BIN_DIR}/chequearconexion"
chmod +x "${TARGET_BIN_DIR}/chequearconexion"
echo "  [OK] Instalado en: ${TARGET_BIN_DIR}/chequearconexion"

# 4. Asegurar ~/.local/bin en PATH
echo ""
echo "[4/4] Configurando PATH del usuario..."
PATH_LINE='export PATH="$HOME/.local/bin:$PATH"'
for rc in "${HOME}/.bashrc" "${HOME}/.zshrc"; do
  if [[ -f "$rc" ]]; then
    if ! grep -Fq '.local/bin' "$rc"; then
      echo "" >> "$rc"
      echo "# chequear-conexion" >> "$rc"
      echo "$PATH_LINE" >> "$rc"
      echo "  [OK] PATH agregado en $rc"
    else
      echo "  [OK] $rc ya incluye ~/.local/bin"
    fi
  fi
done

echo ""
echo "========================================================================="
echo "  INSTALACION COMPLETADA"
echo "========================================================================="
echo "Abre una nueva terminal (o ejecuta 'export PATH=\"\$HOME/.local/bin:\$PATH\"') y corre:"
echo "    chequearconexion"
echo ""
