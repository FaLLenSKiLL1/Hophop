#!/usr/bin/env bash
set -Eeuo pipefail

### ===== COLORS =====
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

trap 'echo -e "${RED}FAILED AT LINE $LINENO${NC}"' ERR

### ===== CONFIGURABLE VARIABLES =====
SNI="www.microsoft.com"
DEST="${SNI}:443"
FINGERPRINT="chrome"

### ===== PATHS =====
BASE="/etc/xray-stable"
CONFIG="$BASE/config.json"
DB="$BASE/users.json"
PRIVATE_KEY_FILE="$BASE/private.key"
PUBLIC_KEY_FILE="$BASE/public.key"
SHORTID_FILE="$BASE/shortid"
SETTINGS_FILE="$BASE/settings.env"

# Создаем директорию с безопасными правами
mkdir -p "$BASE"
chmod 700 "$BASE"

### ===== ROOT CHECK =====
if [[ $EUID -ne 0 ]]; then
  echo -e "${RED}Run as root${NC}"
  exit 1
fi

### ===== DEPENDENCIES =====
echo -e "${YELLOW}Checking dependencies...${NC}"
apt update -qq
apt install -y -qq curl jq openssl qrencode uuid-runtime >/dev/null

### ===== DETECT XRAY =====
XRAY_BIN="$(command -v xray || true)"

if [[ -z "$XRAY_BIN" ]]; then
  echo -e "${YELLOW}Installing Xray...${NC}"
  bash <(curl -fsSL https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh) install
fi

XRAY_BIN="$(command -v xray || echo /usr/local/bin/xray)"

if [[ ! -x "$XRAY_BIN" ]]; then
  echo -e "${RED}Xray not found${NC}"
  exit 1
fi

### ===== FUNCTIONS =====

# Безопасное определение публичного IP (без долгих curl)
get_public_ip() {
  local ip
  # Пытаемся получить IP через маршрут по умолчанию (мгновенно)
  ip=$(ip route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1)
  
  # Проверяем, что это не локальный IP (10.x, 172.16-31.x, 192.168.x)
  if [[ ! $ip =~ ^10\. ]] && [[ ! $ip =~ ^172\.(1[6-9]|2[0-9]|3[01])\. ]] && [[ ! $ip =~ ^192\.168\. ]]; then
    echo "$ip"
    return
  fi
  
  # Фоллбэк на внешние сервисы
  curl -s --max-time 5 ifconfig.me || curl -s --max-time 5 icanhazip.com
}

# Загрузка настроек (чтобы не менять порт при каждом запуске)
load_settings() {
  if [[ -f "$SETTINGS_FILE" ]]; then
    source "$SETTINGS_FILE"
  else
    PORT=$(shuf -i 20000-50000 -n 1)
    SERVER_IP=$(get_public_ip)
    save_settings
  fi
}

save_settings() {
  cat > "$SETTINGS_FILE" <<EOF
PORT="$PORT"
SERVER_IP="$SERVER_IP"
SNI="$SNI"
DEST="$DEST"
FINGERPRINT="$FINGERPRINT"
EOF
  chmod 600 "$SETTINGS_FILE"
}

# Генерация ключей
generate_keys() {
  local output
  output="$($XRAY_BIN x25519 2>&1)" || true

  PRIVATE=$(echo "$output" | grep -i "Private" | awk '{print $3}' || true)
  PUBLIC=$(echo "$output" | grep -i "Public" | awk '{print $3}' || true)

  if [[ -z "$PRIVATE" || -z "$PUBLIC" ]]; then
    echo -e "${RED}Failed to generate Reality keys${NC}"
    exit 1
  fi

  echo "$PRIVATE" > "$PRIVATE_KEY_FILE"
  echo "$PUBLIC" > "$PUBLIC_KEY_FILE"
  chmod 600 "$PRIVATE_KEY_FILE"
  chmod 644 "$PUBLIC_KEY_FILE"
}

init_files() {
  [[ -f "$DB" ]] || { echo '{}' > "$DB"; chmod 600 "$DB"; }
  [[ -f "$PRIVATE_KEY_FILE" ]] || generate_keys
  [[ -f "$SHORTID_FILE" ]] || { openssl rand -hex 8 > "$SHORTID_FILE"; chmod 644 "$SHORTID_FILE"; }
}

# Сборка конфига Xray
build_config() {
  local PRIV PUB SID USERS
  PRIV=$(cat "$PRIVATE_KEY_FILE")
  PUB=$(cat "$PUBLIC_KEY_FILE")
  SID=$(cat "$SHORTID_FILE")
  USERS=$(jq -c '[to_entries[] | {id:.value.uuid, flow:"xtls-rprx-vision"}]' "$DB")

  cat > "$CONFIG" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "vless",
    "settings": {
      "clients": $USERS,
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "$DEST",
        "serverNames": ["$SNI"],
        "privateKey": "$PRIV",
        "shortIds": ["$SID"]
      }
    }
  }],
  "outbounds": [{
    "protocol": "freedom"
  }]
}
EOF
  chmod 644 "$CONFIG"
}

validate_config() {
  if ! "$XRAY_BIN" run -test -config "$CONFIG"; then
    echo -e "${RED}CONFIG INVALID${NC}"
    cat "$CONFIG"
    exit 1
  fi
}

setup_systemd() {
  cat > /etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Reality Stable
After=network.target

[Service]
ExecStart=$XRAY_BIN run -config $CONFIG
Restart=always
RestartSec=3
LimitNOFILE=100000

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable xray >/dev/null 2>&1
}

open_firewall() {
  if command -v ufw >/dev/null 2>&1; then
    ufw allow "$PORT/tcp" >/dev/null 2>&1 && echo -e "${BLUE}UFW: Port $PORT opened${NC}"
  fi
}

start_xray() {
  systemctl restart xray

  sleep 2

  if ! systemctl is-active --quiet xray; then
    echo -e "${RED}Xray failed to start${NC}"
    journalctl -u xray -n 20 --no-pager
    exit 1
  fi
}

# --- USER MANAGEMENT ---

add_user() {
  local name="${1:?Error: Username is required}"
  
  if jq -e --arg n "$name" '.[$n]' "$DB" >/dev/null; then
    echo -e "${YELLOW}User '$name' already exists${NC}"
    return 1
  fi

  local uuid="$($XRAY_BIN uuid)"
  local tmp=$(mktemp)
  jq --arg n "$name" --arg u "$uuid" '. + {($n): {uuid:$u}}' "$DB" > "$tmp"
  mv "$tmp" "$DB"

  rebuild
  show_user "$name"
}

del_user() {
  local name="${1:?Error: Username is required}"
  
  if ! jq -e --arg n "$name" '.[$n]' "$DB" >/dev/null; then
    echo -e "${RED}User '$name' not found${NC}"
    return 1
  fi

  local tmp=$(mktemp)
  jq "del(.\$name)" "$DB" > "$tmp"
  mv "$tmp" "$DB"

  rebuild
  echo -e "${GREEN}User '$name' deleted${NC}"
}

list_users() {
  local count=$(jq 'keys | length' "$DB")
  echo -e "${BLUE}Users ($count):${NC}"
  jq -r 'keys[]' "$DB"
}

show_user() {
  local name="${1:?Error: Username is required}"
  
  local uuid=$(jq -r --arg n "$name" '.[$n].uuid' "$DB")
  if [[ -z "$uuid" || "$uuid" == "null" ]]; then
    echo -e "${RED}User '$name' not found${NC}"
    return 1
  fi

  local pub=$(cat "$PUBLIC_KEY_FILE")
  local sid=$(cat "$SHORTID_FILE")

  # Обновляем IP на случай изменения
  SERVER_IP=$(get_public_ip)

  local link="vless://${uuid}@${SERVER_IP}:${PORT}?encryption=none&security=reality&flow=xtls-rprx-vision&sni=${SNI}&fp=${FINGERPRINT}&pbk=${pub}&sid=${sid}&type=tcp#${name}"

  echo -e "${GREEN}$link${NC}"
  echo "$link" | qrencode -t ANSIUTF8
}

rebuild() {
  build_config
  validate_config
  start_xray
}

uninstall() {
  systemctl stop xray 2>/dev/null || true
  systemctl disable xray 2>/dev/null || true
  rm -f /etc/systemd/system/xray.service
  systemctl daemon-reload
  rm -rf "$BASE"
  echo -e "${GREEN}Xray Stable completely removed${NC}"
}

# ===== MAIN LOGIC =====

# Инициализация файлов (безопасно вызывать всегда)
init_files
load_settings

# Разбор CLI. Блок установки запускается ТОЛЬКО если нет аргументов.
case "${1:-}" in
  add)
    add_user "$2"
    ;;
  del)
    del_user "$2"
    ;;
  list)
    list_users
    ;;
  show)
    show_user "$2"
    ;;
  rebuild)
    rebuild
    echo -e "${GREEN}Config rebuilt and restarted${NC}"
    ;;
  uninstall)
    uninstall
    ;;
  *)
    # === FIRST TIME INSTALL / RECONFIGURE ===
    echo -e "${GREEN}=== Xray Reality STABLE INSTALLER ===${NC}"
    
    build_config
    validate_config
    setup_systemd
    open_firewall
    start_xray

    echo -e "${GREEN}READY${NC}"
    echo "IP: $SERVER_IP"
    echo "PORT: $PORT"
    echo "SNI: $SNI"
    echo ""
    echo -e "${BLUE}Commands:${NC}"
    echo "  $0 add <name>"
    echo "  $0 del <name>"
    echo "  $0 list"
    echo "  $0 show <name>"
    echo "  $0 rebuild"
    echo "  $0 uninstall"
    ;;
esac
