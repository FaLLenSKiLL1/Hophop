#!/bin/bash
# Скрипт автоматической настройки Xray + VLESS + Reality для приложения Happ

set -e

# Цветной вывод
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

echo -e "${GREEN}=== Установка Xray и настройка VLESS+Reality ===${NC}"

# Проверка прав root
if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Пожалуйста, запустите скрипт с правами root (sudo).${NC}"
  exit 1
fi

# Определяем внешний IP
SERVER_IP=$(curl -s ifconfig.me)
if [ -z "$SERVER_IP" ]; then
  SERVER_IP=$(hostname -I | awk '{print $1}')
fi
echo -e "${YELLOW}IP вашего сервера: ${SERVER_IP}${NC}"

# Установка необходимых утилит
echo -e "${GREEN}Устанавливаем зависимости...${NC}"
apt update -y &>/dev/null
apt install -y curl wget uuid-runtime jq openssl &>/dev/null

# Установка Xray-core через официальный скрипт
echo -e "${GREEN}Устанавливаем Xray-core...${NC}"
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install &>/dev/null

# Генерация параметров
echo -e "${GREEN}Генерируем ключи и UUID...${NC}"
UUID=$(cat /proc/sys/kernel/random/uuid)
PRIVATE_KEY=$(/usr/local/bin/xray x25519 | head -1 | awk '{print $3}')
PUBLIC_KEY=$(/usr/local/bin/xray x25519 | tail -1 | awk '{print $3}')
SHORT_ID=$(openssl rand -hex 8)

# Формируем конфиг
CONFIG_FILE="/usr/local/etc/xray/config.json"
cat > $CONFIG_FILE <<EOF
{
  "inbounds": [
    {
      "port": 443,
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
          "show": false,
          "dest": "www.microsoft.com:443",
          "xver": 0,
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

# Открываем порт 443 в фаерволе (если он есть)
if command -v ufw &>/dev/null; then
  ufw allow 443/tcp &>/dev/null
  echo -e "${GREEN}Порт 443 открыт в UFW${NC}"
elif command -v firewall-cmd &>/dev/null; then
  firewall-cmd --permanent --add-port=443/tcp &>/dev/null
  firewall-cmd --reload &>/dev/null
  echo -e "${GREEN}Порт 443 открыт в firewalld${NC}"
else
  echo -e "${YELLOW}Не удалось открыть порт автоматически, сделайте это вручную, если необходимо.${NC}"
fi

# Перезапуск Xray
echo -e "${GREEN}Перезапускаем Xray...${NC}"
systemctl restart xray
systemctl enable xray &>/dev/null

# Проверка статуса
if systemctl is-active --quiet xray; then
  echo -e "${GREEN}Xray успешно запущен!${NC}"
else
  echo -e "${RED}Что-то пошло не так. Проверьте логи: journalctl -u xray${NC}"
  exit 1
fi

# Генерация vless-ссылки для импорта
VLESS_LINK="vless://$UUID@$SERVER_IP:443?flow=xtls-rprx-vision&encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$PUBLIC_KEY&sid=$SHORT_ID&type=tcp&headerType=none#Happ_Server"

echo -e "\n${GREEN}==================================================${NC}"
echo -e "${GREEN}Настройка завершена!${NC}"
echo -e "${YELLOW}Ссылка для импорта (скопируйте целиком):${NC}"
echo -e "${GREEN}$VLESS_LINK${NC}"
echo -e "\n${YELLOW}Или введите параметры вручную в приложении Happ:${NC}"
echo -e "  Адрес (Address):  $SERVER_IP"
echo -e "  Порт (Port):      443"
echo -e "  UUID:             $UUID"
echo -e "  Flow:             xtls-rprx-vision"
echo -e "  Security:         reality"
echo -e "  PublicKey:        $PUBLIC_KEY"
echo -e "  ShortId:          $SHORT_ID"
echo -e "  ServerName (SNI): www.microsoft.com"
echo -e "${GREEN}==================================================${NC}"
