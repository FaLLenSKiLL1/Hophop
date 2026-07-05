#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

echo -e "${GREEN}=== Автоматическая настройка Xray + VLESS+Reality ===${NC}"

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Запустите с root (sudo).${NC}"
  exit 1
fi

# Генерация случайного порта
while true; do
  PORT=$((RANDOM % 10001 + 30000))
  if ! ss -tulpn | grep -q ":$PORT "; then
    break
  fi
done
echo -e "${YELLOW}Порт: $PORT${NC}"

# IP сервера
SERVER_IP=$(curl -s ifconfig.me)
[ -z "$SERVER_IP" ] && SERVER_IP=$(hostname -I | awk '{print $1}')

# Установка зависимостей
apt update -y &>/dev/null || true
apt install -y curl wget uuid-runtime jq openssl &>/dev/null || true

# Проверка и установка Xray (принудительно переустановим, если не работает)
if ! command -v xray &>/dev/null; then
  echo -e "${GREEN}Устанавливаю Xray...${NC}"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
else
  echo -e "${GREEN}Xray уже установлен.${NC}"
fi

# Проверяем, что xray работает
if ! /usr/local/bin/xray x25519 &>/dev/null; then
  echo -e "${RED}Xray не работает. Переустанавливаю...${NC}"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
fi

# Генерация ключей (ОДИН ВЫЗОВ!)
KEY_PAIR=$(/usr/local/bin/xray x25519)
PRIVATE_KEY=$(echo "$KEY_PAIR" | head -1 | awk '{print $3}')
PUBLIC_KEY=$(echo "$KEY_PAIR" | tail -1 | awk '{print $3}')

UUID=$(cat /proc/sys/kernel/random/uuid)
SHORT_ID=$(openssl rand -hex 8)

# Создание конфига
CONFIG_FILE="/usr/local/etc/xray/config.json"
cat > $CONFIG_FILE <<EOF
{
  "inbounds": [
    {
      "port": $PORT,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "$UUID",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "dest": "www.microsoft.com:443",
          "serverNames": ["www.microsoft.com"],
          "privateKey": "$PRIVATE_KEY",
          "shortIds": ["$SHORT_ID"]
        }
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    }
  ]
}
EOF

# Проверка конфига
if /usr/local/bin/xray run -test -config $CONFIG_FILE &>/dev/null; then
  echo -e "${GREEN}Конфигурация верна.${NC}"
else
  echo -e "${RED}Ошибка в конфиге. Вывод:${NC}"
  /usr/local/bin/xray run -test -config $CONFIG_FILE
  exit 1
fi

# Открытие порта в фаерволе
if command -v ufw &>/dev/null; then
  ufw allow $PORT/tcp &>/dev/null
  echo -e "${GREEN}Порт $PORT открыт в UFW.${NC}"
elif command -v firewall-cmd &>/dev/null; then
  firewall-cmd --permanent --add-port=$PORT/tcp &>/dev/null
  firewall-cmd --reload &>/dev/null
  echo -e "${GREEN}Порт $PORT открыт в firewalld.${NC}"
fi

# Перезапуск Xray
systemctl restart xray
systemctl enable xray &>/dev/null

if systemctl is-active --quiet xray; then
  echo -e "${GREEN}Xray успешно запущен!${NC}"
else
  echo -e "${RED}Xray не запустился. Логи:${NC}"
  journalctl -u xray -n 20 --no-pager
  exit 1
fi

# Вывод параметров
VLESS_LINK="vless://$UUID@$SERVER_IP:$PORT?flow=xtls-rprx-vision&encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$PUBLIC_KEY&sid=$SHORT_ID&type=tcp&headerType=none#Happ_Server"

echo -e "\n${GREEN}=================================================="
echo -e "Настройка завершена! Порт: $PORT"
echo -e "${YELLOW}Ссылка для импорта в Happ (скопируйте):${NC}"
echo -e "${GREEN}$VLESS_LINK${NC}"
echo -e "\n${YELLOW}Или введите вручную:${NC}"
echo -e "  Адрес:     $SERVER_IP"
echo -e "  Порт:      $PORT"
echo -e "  UUID:      $UUID"
echo -e "  Flow:      xtls-rprx-vision"
echo -e "  PublicKey: $PUBLIC_KEY"
echo -e "  ShortId:   $SHORT_ID"
echo -e "  SNI:       www.microsoft.com"
echo -e "${GREEN}==================================================${NC}"
