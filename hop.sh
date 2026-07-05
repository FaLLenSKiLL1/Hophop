#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

echo -e "${GREEN}=== Установка Xray + VLESS+Reality на случайный порт ===${NC}"

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Запустите с sudo${NC}"
  exit 1
fi

# Генерируем случайный порт от 30000 до 40000
while true; do
  PORT=$((RANDOM % 10001 + 30000))
  if ! ss -tulpn | grep -q ":$PORT "; then
    break
  fi
done
echo -e "${YELLOW}Выбран порт: $PORT${NC}"

# IP сервера
SERVER_IP=$(curl -s ifconfig.me)
[ -z "$SERVER_IP" ] && SERVER_IP=$(hostname -I | awk '{print $1}')

# Установка зависимостей (если ещё не установлены)
apt update -y &>/dev/null
apt install -y curl wget uuid-runtime jq openssl &>/dev/null

# Установка Xray (если не установлен)
if ! command -v xray &>/dev/null; then
  echo -e "${GREEN}Устанавливаем Xray-core...${NC}"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install &>/dev/null
fi

# Генерация ключей
UUID=$(cat /proc/sys/kernel/random/uuid)
PRIVATE_KEY=$(/usr/local/bin/xray x25519 | head -1 | awk '{print $3}')
PUBLIC_KEY=$(/usr/local/bin/xray x25519 | tail -1 | awk '{print $3}')
SHORT_ID=$(openssl rand -hex 8)

# Создание конфига
cat > /usr/local/etc/xray/config.json <<EOF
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

# Открываем порт в фаерволе
if command -v ufw &>/dev/null; then
  ufw allow $PORT/tcp &>/dev/null
  echo -e "${GREEN}Порт $PORT открыт в UFW${NC}"
elif command -v firewall-cmd &>/dev/null; then
  firewall-cmd --permanent --add-port=$PORT/tcp &>/dev/null
  firewall-cmd --reload &>/dev/null
  echo -e "${GREEN}Порт $PORT открыт в firewalld${NC}"
fi

# Перезапуск Xray
systemctl restart xray
systemctl enable xray &>/dev/null

if systemctl is-active --quiet xray; then
  echo -e "${GREEN}Xray успешно запущен на порту $PORT${NC}"
else
  echo -e "${RED}Ошибка запуска. Проверьте логи: journalctl -u xray -n 20${NC}"
  exit 1
fi

# Ссылка для импорта
VLESS_LINK="vless://$UUID@$SERVER_IP:$PORT?flow=xtls-rprx-vision&encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$PUBLIC_KEY&sid=$SHORT_ID&type=tcp&headerType=none#Happ_Server_$PORT"

echo -e "\n${GREEN}==================================================${NC}"
echo -e "${GREEN}Настройка завершена! Порт: $PORT${NC}"
echo -e "${YELLOW}Ссылка для импорта (скопируйте целиком):${NC}"
echo -e "${GREEN}$VLESS_LINK${NC}"
echo -e "\n${YELLOW}Или введите параметры вручную в Happ:${NC}"
echo -e "  Адрес:  $SERVER_IP"
echo -e "  Порт:   $PORT"
echo -e "  UUID:   $UUID"
echo -e "  Flow:   xtls-rprx-vision"
echo -e "  PublicKey: $PUBLIC_KEY"
echo -e "  ShortId:   $SHORT_ID"
echo -e "  SNI:       www.microsoft.com"
echo -e "${GREEN}==================================================${NC}"
