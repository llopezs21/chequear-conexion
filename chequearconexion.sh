#!/usr/bin/env bash
set -u

SERVER="${1:-speedtest.mia11.us.leaseweb.net}"
PING_COUNT="${PING_COUNT:-10}"
STREAMS="${STREAMS:-4}"
MAX_PASSES="${MAX_PASSES:-2}"
PORTS=(5201 5202 5203 5204 5205 5206 5207 5208 5209 5210)

OS_NAME="$(uname -s)"
OS_ARCH="$(uname -m)"
if [[ "$OS_NAME" == "Linux" && -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_DESC="${PRETTY_NAME:-Linux} ($OS_ARCH)"
elif [[ "$OS_NAME" == "Darwin" ]]; then
  OS_DESC="macOS $(sw_vers -productVersion 2>/dev/null || echo "") ($OS_ARCH)"
else
  OS_DESC="$OS_NAME ($OS_ARCH)"
fi

LOG_DIR="${HOME}/.local/share/chequearconexion/logs"
mkdir -p "$LOG_DIR"
TIMESTAMP_DISPLAY="$(date '+%Y-%m-%d %H:%M:%S')"
LOG_FILE="${LOG_DIR}/diagnostico_$(date '+%Y%m%d_%H%M%S').log"

log_line() {
  echo -e "$1" | tee -a "$LOG_FILE"
}

check_requirements() {
  local missing=()
  for bin in ping curl iperf3; do
    if ! command -v "$bin" >/dev/null 2>&1; then
      missing+=("$bin")
    fi
  done

  if ! command -v python3 >/dev/null 2>&1 && ! command -v jq >/dev/null 2>&1; then
    missing+=("python3 o jq")
  fi

  if [[ ${#missing[@]} -gt 0 ]]; then
    log_line "ERROR: Faltan requisitos: ${missing[*]}"
    log_line "Ejecuta ./install.sh para instalar las dependencias automaticamente."
    exit 1
  fi
}

get_public_ip() {
  local family="$1"
  local ip=""
  if [[ "$family" == "4" ]]; then
    ip="$(curl -4 -fsS --max-time 5 https://api4.ipify.org 2>/dev/null || curl -4 -fsS --max-time 5 https://ipv4.icanhazip.com 2>/dev/null || true)"
  else
    ip="$(curl -6 -fsS --max-time 5 https://api6.ipify.org 2>/dev/null || curl -6 -fsS --max-time 5 https://ipv6.icanhazip.com 2>/dev/null || true)"
  fi
  ip="$(echo "$ip" | tr -d '[:space:]')"
  if [[ -n "$ip" ]]; then
    echo "$ip"
  else
    echo "No disponible"
  fi
}

run_ping_test() {
  local family="$1"
  local out=""
  if [[ "$OS_NAME" == "Darwin" ]]; then
    if [[ "$family" == "6" ]]; then
      out="$(ping6 -c "$PING_COUNT" "$SERVER" 2>&1 || true)"
    else
      out="$(ping -c "$PING_COUNT" "$SERVER" 2>&1 || true)"
    fi
  else
    out="$(ping "-${family}" -c "$PING_COUNT" "$SERVER" 2>&1 || true)"
  fi

  local loss="N/A"
  if [[ "$out" =~ ([0-9]+(\.[0-9]+)?)%[[:space:]]*(packet[[:space:]]*)?loss ]]; then
    loss="${BASH_REMATCH[1]}%"
  fi

  local summary="Error / No disponible"
  if [[ "$out" =~ ([0-9.]+)/([0-9.]+)/([0-9.]+)/([0-9.]+)[[:space:]]*ms ]]; then
    summary="${BASH_REMATCH[1]} / ${BASH_REMATCH[2]} / ${BASH_REMATCH[3]} ms"
  elif [[ "$loss" == "100%" || "$loss" == "100.0%" ]]; then
    summary="100% perdida"
  fi

  printf '%s|%s\n' "$summary" "$loss"
}

parse_iperf_json() {
  local direction="$1"
  local json_input="$2"

  if command -v python3 >/dev/null 2>&1; then
    python3 - "$direction" <<'PY' "$json_input"
import json, sys
direction = sys.argv[1]
raw = sys.argv[2]
try:
    data = json.loads(raw)
except Exception:
    print("ERR|NON_JSON")
    sys.exit(0)
if data.get("error"):
    print("ERR|" + str(data["error"]))
    sys.exit(0)
end = data.get("end") or {}
if direction == "download":
    bps = (end.get("sum_received") or {}).get("bits_per_second")
    if bps is None:
        bps = (end.get("sum_sent") or {}).get("bits_per_second")
else:
    bps = (end.get("sum_sent") or {}).get("bits_per_second")
    if bps is None:
        bps = (end.get("sum_received") or {}).get("bits_per_second")
if bps is None:
    print("ERR|NO_BPS")
else:
    print(f"OK|{bps / 1_000_000:.2f}")
PY
  else
    local err
    err="$(printf '%s' "$json_input" | jq -r '.error // empty' 2>/dev/null || echo "NON_JSON")"
    if [[ -n "$err" ]]; then
      echo "ERR|$err"
      return
    fi
    local bps=""
    if [[ "$direction" == "download" ]]; then
      bps="$(printf '%s' "$json_input" | jq -r '.end.sum_received.bits_per_second // .end.sum_sent.bits_per_second // empty' 2>/dev/null)"
    else
      bps="$(printf '%s' "$json_input" | jq -r '.end.sum_sent.bits_per_second // .end.sum_received.bits_per_second // empty' 2>/dev/null)"
    fi
    if [[ -n "$bps" ]]; then
      awk -v b="$bps" 'BEGIN { printf "OK|%.2f\n", b/1000000 }'
    else
      echo "ERR|NO_BPS"
    fi
  fi
}

run_iperf3_test() {
  local family="$1"
  local direction="$2"
  local dir_label="Subida"
  local extra_flag=()
  if [[ "$direction" == "download" ]]; then
    dir_label="Bajada"
    extra_flag=("-R")
  fi

  local pass port raw parsed status val
  for ((pass=1; pass<=MAX_PASSES; pass++)); do
    for port in "${PORTS[@]}"; do
      echo "  -> IPv${family} ${dir_label}: probando puerto ${port} (intento ${pass}/${MAX_PASSES})..." >&2
      raw="$(iperf3 "-${family}" -c "$SERVER" -p "$port" -P "$STREAMS" --connect-timeout 5000 -J "${extra_flag[@]}" 2>&1 || true)"
      parsed="$(parse_iperf_json "$direction" "$raw")"
      status="${parsed%%|*}"
      val="${parsed#*|}"
      if [[ "$status" == "OK" ]]; then
        echo "${val} Mbps (p:${port})"
        return 0
      fi
      if [[ "$val" =~ No\ route|unreachable|Network\ is\ unreachable|Name\ or\ service\ not\ known ]]; then
        echo "No disponible"
        return 1
      fi
      sleep 0.5
    done
    if [[ "$pass" -lt "$MAX_PASSES" ]]; then
      sleep 2
    fi
  done

  echo "Fallido"
  return 1
}

log_line "========================================================================="
log_line "  DIAGNOSTICO DE CONEXION IPv4 vs IPv6"
log_line "========================================================================="
log_line "Sistema      : ${OS_DESC}"
log_line "Fecha y hora : ${TIMESTAMP_DISPLAY}"
log_line "Servidor     : ${SERVER} (puertos ${PORTS[0]}-${PORTS[${#PORTS[@]}-1]})"
log_line "Hilos iperf3 : ${STREAMS}"
log_line ""

log_line "[1/4] Verificando requisitos y detectando IPs publicas..."
check_requirements
log_line "  iperf3 encontrado : $(command -v iperf3)"
PUB_IPV4="$(get_public_ip 4)"
PUB_IPV6="$(get_public_ip 6)"
log_line "  IP publica IPv4   : ${PUB_IPV4}"
log_line "  IP publica IPv6   : ${PUB_IPV6}"
log_line ""

log_line "[2/4] Ejecutando ping (-c ${PING_COUNT}) hacia ${SERVER}..."
PING4_RES="$(run_ping_test 4)"
PING4_SUM="${PING4_RES%%|*}"
PING4_LOSS="${PING4_RES#*|}"
log_line "  Ping IPv4 : ${PING4_SUM} | Perdida: ${PING4_LOSS}"

PING6_RES="$(run_ping_test 6)"
PING6_SUM="${PING6_RES%%|*}"
PING6_LOSS="${PING6_RES#*|}"
log_line "  Ping IPv6 : ${PING6_SUM} | Perdida: ${PING6_LOSS}"
log_line ""

log_line "[3/4] Ejecutando iperf3 IPv4 (-4 -P ${STREAMS})..."
if [[ "$PUB_IPV4" == "No disponible" && "$PING4_SUM" == "Error / No disponible" ]]; then
  DOWN4="No disponible"
  UP4="No disponible"
else
  DOWN4="$(run_iperf3_test 4 download)"
  log_line "  Bajada IPv4 : ${DOWN4}"
  UP4="$(run_iperf3_test 4 upload)"
  log_line "  Subida IPv4 : ${UP4}"
fi
log_line ""

log_line "[4/4] Ejecutando iperf3 IPv6 (-6 -P ${STREAMS})..."
if [[ "$PUB_IPV6" == "No disponible" && "$PING6_SUM" == "Error / No disponible" ]]; then
  DOWN6="No disponible"
  UP6="No disponible"
else
  DOWN6="$(run_iperf3_test 6 download)"
  log_line "  Bajada IPv6 : ${DOWN6}"
  UP6="$(run_iperf3_test 6 upload)"
  log_line "  Subida IPv6 : ${UP6}"
fi
log_line ""

log_line "========================================================================="
log_line "  RESUMEN COMPARATIVO: IPv4 vs IPv6"
log_line "========================================================================="
log_line "$(printf '%-24s %-24s %s' 'Metrica' 'IPv4' 'IPv6')"
log_line "$(printf '%-24s %-24s %s' '-------' '----' '----')"
log_line "$(printf '%-24s %-24s %s' 'IP de salida' "$PUB_IPV4" "$PUB_IPV6")"
log_line "$(printf '%-24s %-24s %s' 'Latencia Min/Avg/Max' "$PING4_SUM" "$PING6_SUM")"
log_line "$(printf '%-24s %-24s %s' 'Perdida de paquetes' "$PING4_LOSS" "$PING6_LOSS")"
log_line "$(printf '%-24s %-24s %s' "Bajada (-R, -P ${STREAMS})" "$DOWN4" "$DOWN6")"
log_line "$(printf '%-24s %-24s %s' "Subida (-P ${STREAMS})" "$UP4" "$UP6")"
log_line "========================================================================="
echo ""
echo "Log guardado en: ${LOG_FILE}"
