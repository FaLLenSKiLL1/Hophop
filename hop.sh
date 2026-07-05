#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

echo -e "${GREEN}=== Установка Xray + VLESS+Reality на случайный порт ===${NC}"

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Запустите с правами root (sudo).${NC}"
  exit 1
fi

# Генерация случайного свободного порта от 30000 до 40000
while true; do
  PORT=$((RANDOM % 10001 + 30000))
  if ! ss -tulpn | grep -q ":$PORT "; then
    break
  fi
done
echo -e "${YELLOW}Выбран порт: $PORT${NC}"

# Определяем внешний IP
SERVER_IP=$(curl -s ifconfig.me)
[ -z "$SERVER_IP" ] && SERVER_IP=$(hostname -I | awk '{print $1}')

# Установка зависимостей
apt update -y &>/dev/null
apt install -y curl wget uuid-runtime jq openssl &>/dev/null

# Установка Xray (если не установлен)
if ! command -v xray &>/dev/null; then
  echo -e "${GREEN}Устанавливаем Xray-core...${NC}"
  bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install &>/dev/null
fi

# Генерация UUID
UUID=$(cat /proc/sys/kernel/random/uuid)

# Генерация ключей Reality (один вызов, сохраняем вывод)
KEY_OUTPUT=$(/usr/local/bin/xray x25519)
PRIVATE_KEY=$(echo "$KEY_OUTPUT" | head -1 | awk '{print $3}')
PUBLIC_KEY=$(echo "$KEY_OUTPUT" | tail -1 | awk '{print $3}')

# Генерация ShortId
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

echo -e "${GREEN}Конфигурация записана в $CONFIG_FILE${NC}"

# Проверка синтаксиса конфига
if ! /usr/local/bin/xray run -test -config $CONFIG_FILE &>/dev/null; then
  echo -e "${RED}Ошибка в конфиге. Проверьте синтаксис.${NC}"
  /usr/local/bin/xray run -test -config $CONFIG_FILE
  exit 1
fi

# Открытие порта в фаерволе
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

# Проверка статуса
if systemctl is-active --quiet xray; then
  echo -e "${GREEN}Xray успешно запущен на порту $PORT${NC}"
else
  echo -e "${RED}Не удалось запустить Xray. Проверьте логи: journalctl -u xray -n 20${NC}"
  exit 1
fi

# Генерация vless-ссылки
VLESS_LINK="vless://$UUID@$SERVER_IP:$PORT?flow=xtls-rprx-vision&encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$PUBLIC_KEY&sid=$SHORT_ID&type=tcp&headerType=none#Happ_Server_$PORT"

echo -e "\n${GREEN}==================================================${NC}"
echo -e "${GREEN}Настройка завершена! Порт: $PORT${NC}"
echo -e "${YELLOW}Ссылка для импорта (скопируйте целиком):${NC}"
echo -e "${GREEN}$VLESS_LINK${NC}"
echo -e "\n${YELLOW}Или введите параметры вручную:${NC}"
echo -e "  Адрес:     $SERVER_IP"
echo -e "  Порт:      $PORT"
echo -e "  UUID:      $UUID"
echo -e "  Flow:      xtls-rprx-vision"
echo -e "  PublicKey: $PUBLIC_KEY"
echo -e "  ShortId:   $SHORT_ID"
echo -e "  SNI:       www.microsoft.com"
echo -e "${GREEN}==================================================${NC}"
