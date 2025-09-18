#!/bin/bash

# Пути конфигурации
CONFIG_DIR="$HOME/.ssh/config.d"
MAIN_CONFIG="$HOME/.ssh/config"

# Параметры по умолчанию
DEFAULT_PORT=22
DEFAULT_USER=$(whoami)
DEFAULT_KEY="$HOME/.ssh/id_rsa"

show_help() {
    cat << EOF
SSH Config Generator v2.4

Использование:
  ./ssh-confgen.sh [ОПЦИИ] --group ИМЯ_ГРУППЫ --alias АЛИАС --host ХОСТ

Обязательные параметры:
  -g, --group ИМЯ_ГРУППЫ   Имя группы конфигов (например: work, home, clients)
  -a, --alias АЛИАС         Алиас для подключения (например: db-prod)
  -h, --host АДРЕС          IP-адрес или доменное имя сервера

Опциональные параметры:
  -u, --user ПОЛЬЗОВАТЕЛЬ   Имя пользователя (по умолчанию: $DEFAULT_USER)
  -p, --port ПОРТ           SSH порт (по умолчанию: $DEFAULT_PORT)
  -i, --identity-file ПУТЬ  Путь к приватному ключу (по умолчанию: $DEFAULT_KEY)
  -j, --jump-host АЛИАС     Алиас jump host сервера (nexthop)
  --help                    Показать эту справку

Дополнительные опции:
  --no-include              Не добавлять Include в основной конфиг
  --test                    Проверить конфиг без сохранения

Примеры:
  # Базовое использование
  ./ssh-confgen.sh -g work -a node1 --host 10.1.1.5 -u admin -p 2222

  # С кастомным ключом и jump host
  ./ssh-confgen.sh --group production --alias web-server --host example.com \\
    --user deploy --identity-file ~/.ssh/deploy_key --jump-host bastion

  # Проверка конфигурации
  ./ssh-confgen.sh -g test --alias testhost --host 1.1.1.1 --test
EOF
}

# Функция для проверки существования алиаса в других группах
check_alias_in_other_groups() {
    local alias="$1"
    local current_group="$2"
    local conflict_files=()
    
    # Ищем алиас во всех конфигурационных файлах, кроме текущей группы
    for config_file in "$CONFIG_DIR"/*.conf; do
        if [[ -f "$config_file" && "$(basename "$config_file")" != "${current_group}.conf" ]]; then
            if grep -q "^Host $alias$" "$config_file"; then
                conflict_files+=("$config_file")
            fi
        fi
    done
    
    if [[ ${#conflict_files[@]} -gt 0 ]]; then
        echo "Предупреждение: Алиас '$alias' уже существует в других группах:"
        for file in "${conflict_files[@]}"; do
            echo "  - $(basename "$file" .conf)"
        done
        echo ""
        
        read -p "Продолжить создание дубликата? (y/N): " -n 1 -r
        echo ""
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "Операция отменена."
            exit 1
        fi
    fi
}

# Функция для удаления блока конфигурации по алиасу
remove_host_block() {
    local file="$1"
    local alias="$2"
    local temp_file=$(mktemp)
    
    awk -v alias="$alias" '
        BEGIN { in_block = 0; skip = 0 }
        /^Host / {
            if (in_block) {
                in_block = 0
                skip = 0
            }
            if ($0 == "Host " alias) {
                in_block = 1
                skip = 1
                next
            }
        }
        skip && /^[[:space:]]/ { next }
        /^[[:space:]]*$/ && in_block { 
            in_block = 0
            next 
        }
        { print }
    ' "$file" > "$temp_file"
    
    mv "$temp_file" "$file"
}

# Парсинг аргументов
while [[ $# -gt 0 ]]; do
    key="$1"
    case $key in
        -g|--group)
        GROUP_NAME="$2"
        shift; shift ;;
        -a|--alias)
        SERVER_ALIAS="$2"
        shift; shift ;;
        -h|--host)
        HOST_ADDR="$2"
        shift; shift ;;
        -u|--user)
        USER_NAME="$2"
        shift; shift ;;
        -p|--port)
        SSH_PORT="$2"
        shift; shift ;;
        -i|--identity-file)
        IDENTITY_FILE="$2"
        shift; shift ;;
        -j|--jump-host)
        JUMP_HOST="$2"
        shift; shift ;;
        --test)
        TEST_MODE=1
        shift ;;
        --no-include)
        NO_INCLUDE=1
        shift ;;
        --help)
        show_help
        exit 0 ;;
        *)
        echo "Ошибка: Неизвестный параметр $1"
        show_help
        exit 1 ;;
    esac
done

# Валидация параметров
if [[ -z "$GROUP_NAME" || -z "$SERVER_ALIAS" || -z "$HOST_ADDR" ]]; then
    echo "Ошибка: Не указаны обязательные параметры!"
    show_help
    exit 1
fi

# Установка значений по умолчанию
USER_NAME=${USER_NAME:-$DEFAULT_USER}
SSH_PORT=${SSH_PORT:-$DEFAULT_PORT}
IDENTITY_FILE=${IDENTITY_FILE:-$DEFAULT_KEY}

# Проверка существования ключа
if [[ ! -f "$IDENTITY_FILE" ]]; then
    echo "Ошибка: Файл ключа не найден: $IDENTITY_FILE"
    exit 1
fi

# Тестовый режим
if [[ -n "$TEST_MODE" ]]; then
    echo "Тестовый режим. Сгенерированный конфиг:"
    echo "----------------------------------------"
    echo "Host $SERVER_ALIAS"
    echo "    HostName $HOST_ADDR"
    echo "    User $USER_NAME"
    echo "    Port $SSH_PORT"
    echo "    IdentityFile $IDENTITY_FILE"
    [[ -n "$JUMP_HOST" ]] && echo "    ProxyJump $JUMP_HOST"
    echo "    ServerAliveInterval 60"
    echo "----------------------------------------"
    exit 0
fi

# Создание структуры каталогов
mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

# Добавление Include в основной конфиг
if [[ -z "$NO_INCLUDE" ]] && ! grep -q "Include config.d/*" "$MAIN_CONFIG"; then
    echo -e "\n# Auto-included configs\nInclude config.d/*" >> "$MAIN_CONFIG"
    chmod 600 "$MAIN_CONFIG"
fi

# Проверка на наличие алиаса в других группах
check_alias_in_other_groups "$SERVER_ALIAS" "$GROUP_NAME"

# Генерация конфига
GROUP_FILE="$CONFIG_DIR/${GROUP_NAME}.conf"

# Проверяем, существует ли алиас в файле
if [[ -f "$GROUP_FILE" ]] && grep -q "^Host $SERVER_ALIAS$" "$GROUP_FILE"; then
    # Алиас существует - редактируем существующую запись
    echo "Обновление существующей конфигурации для '$SERVER_ALIAS'"
    
    # Создаем временный файл
    TEMP_FILE=$(mktemp)
    
    # Копируем и редактируем конфиг
    awk -v alias="$SERVER_ALIAS" \
        -v host="$HOST_ADDR" \
        -v user="$USER_NAME" \
        -v port="$SSH_PORT" \
        -v key="$IDENTITY_FILE" \
        -v jump="$JUMP_HOST" '
    BEGIN { in_block = 0; block_updated = 0 }
    /^Host / {
        if (in_block) {
            in_block = 0
        }
        if ($0 == "Host " alias) {
            in_block = 1
            block_updated = 1
            print "Host " alias
            print "    HostName " host
            print "    User " user
            print "    Port " port
            print "    IdentityFile " key
            if (jump != "") {
                print "    ProxyJump " jump
            }
            print "    ServerAliveInterval 60"
            print "    StrictHostKeyChecking accept-new"
            print "    LogLevel ERROR"
            print ""
            next
        }
    }
    in_block && /^[[:space:]]*(HostName|User|Port|IdentityFile|ProxyJump|ServerAliveInterval|StrictHostKeyChecking|LogLevel)/ {
        # Пропускаем старые параметры внутри блока
        next
    }
    /^[[:space:]]*$/ && in_block {
        # Пропускаем пустые строки внутри блока
        next
    }
    /^Host / {
        # Начало нового блока - выходим из текущего
        in_block = 0
    }
    {
        print $0
    }
    END {
        if (!block_updated) {
            # Если блок не был обновлен, добавляем его в конец
            print ""
            print "Host " alias
            print "    HostName " host
            print "    User " user
            print "    Port " port
            print "    IdentityFile " key
            if (jump != "") {
                print "    ProxyJump " jump
            }
            print "    ServerAliveInterval 60"
            print "    StrictHostKeyChecking accept-new"
            print "    LogLevel ERROR"
        }
    }
    ' "$GROUP_FILE" > "$TEMP_FILE"
    
    # Заменяем оригинальный файл
    mv "$TEMP_FILE" "$GROUP_FILE"
else
    # Алиас не существует - добавляем новую запись
    echo "Добавление новой конфигурации для '$SERVER_ALIAS'"
    {
        if [[ -f "$GROUP_FILE" ]]; then
            echo ""
        fi
        echo "# Группа: $GROUP_NAME (сгенерировано $(date))"
        echo "Host $SERVER_ALIAS"
        echo "    HostName $HOST_ADDR"
        echo "    User $USER_NAME"
        echo "    Port $SSH_PORT"
        echo "    IdentityFile $IDENTITY_FILE"
        [[ -n "$JUMP_HOST" ]] && echo "    ProxyJump $JUMP_HOST"
        echo "    ServerAliveInterval 60"
        echo "    StrictHostKeyChecking accept-new"
        echo "    LogLevel ERROR"
        echo ""
    } >> "$GROUP_FILE"
fi

# Установка прав
chmod 600 "$GROUP_FILE"

echo "Успешно! Конфиг добавлен/обновлен в группе '$GROUP_NAME'"
echo "Файл: $GROUP_FILE"
echo "Для подключения используйте: ssh $SERVER_ALIAS"
