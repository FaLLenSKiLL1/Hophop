#!/usr/bin/env bash
set -Eeuo pipefail

### ===== CONFIG =====
CONFIG_DIR="/usr/local/etc/xray"
CONFIG="$CONFIG_DIR/config.json"
DB="/etc/xray/users.json"
SHORTID_FILE="/etc/xray/shortid"
PRIVKEY_FILE="/etc/xray/private.key"
PUBKEY_FILE="/etc/xray/public.key"
XRAY_BIN="$(command -v xray || echo /usr/local/bin/xray)"
SERVER_IP=""
PORT=""
DEST="www.microsoft.com:443"

### ===== COLORS =====
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

trap 'echo -e "${RED}Ошибка на строке $LINENO${NC}"' ERR

mkdir -p "$CONFIG_DIR"
mkdir -p /etc/xray

apt update -y >/dev/null 2>&1
apt install -y curl jq openssl qrencode uuid-runtime >/dev/null 2>&1

### ===== INSTALL XRAY =====
if ! command -v xray >/dev/null; then
  echo -e "${YELLOW}Installing Xray...${NC}"
  bash <(curl -fsSL https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh) install
fi

XRAY_BIN="$(command -v xray || echo /usr/local/bin/xray)"

### ===== INIT SERVER =====
init_server() {

  SERVER_IP=$(curl -s ifconfig.me || hostname -I | awk '{print $1}')

  if [[ ! -f "$PORT_FILE" ]]; then
    PORT=$(shuf -i 20000-50000 -n 1)
  fi

  # ensure DB
  [[ -f "$DB" ]] || echo '{}' > "$DB"

  # generate keys once
  if [[ ! -f "$PRIVKEY_FILE" ]]; then
    KEYS=$($XRAY_BIN x25519)
    echo "$KEYS" | awk '/Private/ {print $3}' > "$PRIVKEY_FILE"
    echo "$KEYS" | awk '/Public/ {print $3}' > "$PUBKEY_FILE"
    openssl rand -hex 8 > "$SHORTID_FILE"
  fi

  # systemd
  cat > /etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Reality VPN
After=network.target

[Service]
ExecStart=$XRAY_BIN run -config $CONFIG
Restart=always
LimitNOFILE=100000

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable xray >/dev/null 2>&1
}

### ===== BUILD CONFIG =====
build_config() {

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
        "serverNames": ["www.microsoft.com"],
        "privateKey": "$(cat $PRIVKEY_FILE)",
        "shortIds": ["$(cat $SHORTID_FILE)"]
      }
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
EOF
}

### ===== RESTART =====
restart_xray() {
  $XRAY_BIN run -test -config "$CONFIG"
  systemctl restart xray
}

### ===== ADD USER =====
add_user() {
  name="$1"
  uuid=$($XRAY_BIN uuid)

  tmp=$(mktemp)
  jq --arg n "$name" --arg u "$uuid" '. + {($n): {uuid:$u}}' "$DB" > "$tmp"
  mv "$tmp" "$DB"

  rebuild
  show_user "$name"
}

### ===== DEL USER =====
del_user() {
  name="$1"
  tmp=$(mktemp)
  jq "del(.\"$name\")" "$DB" > "$tmp"
  mv "$tmp" "$DB"

  rebuild
}

### ===== LIST USERS =====
list_users() {
  jq -r 'keys[]' "$DB"
}

### ===== SHOW USER =====
show_user() {
  name="$1"

  uuid=$(jq -r --arg n "$name" '.[$n].uuid' "$DB")
  pub=$(cat "$PUBKEY_FILE")
  sid=$(cat "$SHORTID_FILE")

  PORT=$(grep '"port"' "$CONFIG" | head -1 | grep -o '[0-9]\+')

  link="vless://${uuid}@${SERVER_IP}:${PORT}?security=reality&flow=xtls-rprx-vision&sni=www.microsoft.com&fp=chrome&pbk=${pub}&sid=${sid}&type=tcp#${name}"

  echo -e "${GREEN}$link${NC}"
  echo "$link" | qrencode -t ANSIUTF8
}

### ===== REBUILD =====
rebuild() {
  build_config
  restart_xray
}

### ===== INIT FLOW =====
if [[ ! -f "$CONFIG" ]]; then
  init_server
  build_config
  systemctl start xray
fi

SERVER_IP=$(curl -s ifconfig.me || hostname -I | awk '{print $1}')
PORT=$(grep '"port"' "$CONFIG" | head -1 | grep -o '[0-9]\+')

### ===== CLI =====
cmd="${1:-}"

case "$cmd" in
  add) add_user "$2" ;;
  del) del_user "$2" ;;
  list) list_users ;;
  show) show_user "$2" ;;
  rebuild) rebuild ;;
  *)
    echo "Usage:"
    echo "  vpn add name"
    echo "  vpn del name"
    echo "  vpn list"
    echo "  vpn show name"
    echo "  vpn rebuild"
    ;;
esac
