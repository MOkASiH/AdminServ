#!/bin/bash
# ftp_backup.sh — скрипт резервного копирования каталога с загрузкой на FTP
# Автор: Пискунов Д.А., ИКС-23-1б
# Формат вызова:
#   ftp_backup.sh <каталог> <IP/префикс>
#   ftp_backup.sh <каталог> <IP> <маска>
# Переменные окружения: FTP_LOGIN, FTP_PASSWORD

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# ---------- Константы ----------
readonly SCAN_TIMEOUT=3
readonly UPLOAD_TIMEOUT=15
readonly LOG_PREFIX="[ftp_backup]"

# ---------- Утилиты ----------

now() { date '+%Y-%m-%d %H:%M:%S'; }
log_info()  { echo "$(now) ${LOG_PREFIX} INFO:  $*"; }
log_error() { echo "$(now) ${LOG_PREFIX} ERROR: $*" >&2; }
die()       { log_error "$@"; exit 1; }

# Валидация IP-адреса (4 октета, 0-255, без лидирующих нулей)
validate_ip() {
    local addr="$1"
    local IFS='.'
    read -ra parts <<< "$addr"
    [[ ${#parts[@]} -eq 4 ]] || return 1
    for part in "${parts[@]}"; do
        [[ "$part" =~ ^[0-9]+$ ]] || return 1
        (( part >= 0 && part <= 255 )) || return 1
        [[ ${#part} -gt 1 && "${part:0:1}" == "0" ]] && return 1
    done
    return 0
}

# IP → целое число (32 бита)
ip2int() {
    local IFS='.'
    read -ra o <<< "$1"
    printf '%d' $(( (o[0] << 24) + (o[1] << 16) + (o[2] << 8) + o[3] ))
}

# Целое число → IP
int2ip() {
    local val="$1"
    printf '%d.%d.%d.%d' \
        $(( (val >> 24) & 0xFF )) \
        $(( (val >> 16) & 0xFF )) \
        $(( (val >> 8)  & 0xFF )) \
        $(( val & 0xFF ))
}

# Валидация маски подсети (непрерывные единицы)
validate_mask() {
    local mask_str="$1"
    validate_ip "$mask_str" || return 1
    local mask_val
    mask_val=$(ip2int "$mask_str")
    local inv=$(( ~mask_val & 0xFFFFFFFF ))
    if (( inv == 0 )); then
        return 0  # /32
    fi
    (( (inv & (inv + 1)) == 0 )) || return 1
    return 0
}

# Префикс (число бит) → маска (32-битное число)
prefix2mask() {
    local pfx="$1"
    if (( pfx == 0 )); then
        echo 0
    else
        printf '%d' $(( (0xFFFFFFFF << (32 - pfx)) & 0xFFFFFFFF ))
    fi
}

# Подсчёт единичных бит в маске
mask2prefix() {
    local val="$1"
    local cnt=0
    local tmp="$val"
    while (( tmp > 0 )); do
        (( cnt += tmp & 1 ))
        (( tmp >>= 1 ))
    done
    echo "$cnt"
}

# Проверка доступности FTP (порт 21) через nc
check_ftp_port() {
    local target="$1"
    nc -z -w "$SCAN_TIMEOUT" "$target" 21 &>/dev/null
}

# ---------- Основная логика ----------

# Проверка количества аргументов
if (( $# < 2 || $# > 3 )); then
    log_error "Неверное количество аргументов"
    echo "Синтаксис: $0 <каталог> <IP/префикс | IP маска>" >&2
    exit 1
fi

BACKUP_DIR="$1"

# Валидация пути
[[ "$BACKUP_DIR" == /* ]] || die "Путь должен быть абсолютным: $BACKUP_DIR"
[[ -d "$BACKUP_DIR" ]]    || die "Каталог не найден: $BACKUP_DIR"

# Разбор сетевого адреса
if (( $# == 2 )); then
    # Формат IP/prefix
    [[ "$2" == */* ]] || die "Ожидается формат IP/префикс, получено: $2"
    NET_ADDR="${2%%/*}"
    NET_PFX="${2##*/}"
    validate_ip "$NET_ADDR" || die "Некорректный IP: $NET_ADDR"
    [[ "$NET_PFX" =~ ^[0-9]+$ ]] || die "Префикс должен быть числом: $NET_PFX"
    (( NET_PFX >= 0 && NET_PFX <= 32 )) || die "Префикс вне диапазона 0-32: $NET_PFX"
    MASK_VAL=$(prefix2mask "$NET_PFX")
else
    # Формат IP mask
    NET_ADDR="$2"
    MASK_INPUT="$3"
    validate_ip "$NET_ADDR"   || die "Некорректный IP: $NET_ADDR"
    validate_mask "$MASK_INPUT" || die "Некорректная маска: $MASK_INPUT"
    MASK_VAL=$(ip2int "$MASK_INPUT")
fi

# Расчёт сетевого диапазона
ADDR_INT=$(ip2int "$NET_ADDR")
NET_ID=$(( ADDR_INT & MASK_VAL ))
BCAST=$(( NET_ID | (~MASK_VAL & 0xFFFFFFFF) ))

FIRST_HOST=$(( NET_ID + 1 ))
LAST_HOST=$(( BCAST - 1 ))

if (( FIRST_HOST > LAST_HOST )); then
    die "В данной сети нет адресов для сканирования"
fi

NUM_HOSTS=$(( LAST_HOST - FIRST_HOST + 1 ))
PFX_DISPLAY=$(mask2prefix "$MASK_VAL")
log_info "Сеть: $(int2ip $NET_ID)/$PFX_DISPLAY, адресов для проверки: $NUM_HOSTS"

# Проверка учётных данных
FTP_LOGIN="${FTP_LOGIN:?Переменная FTP_LOGIN не установлена}"
FTP_PASSWORD="${FTP_PASSWORD:?Переменная FTP_PASSWORD не установлена}"

# Создание архива
FOLDER_NAME=$(basename "$BACKUP_DIR")
DT_STAMP=$(date '+%Y%m%d_%H%M%S')
ARCHIVE_FILE="${FOLDER_NAME}_backup_${DT_STAMP}.tar.gz"
ARCHIVE_FULL="/tmp/${ARCHIVE_FILE}"

log_info "Создание архива: $ARCHIVE_FULL"
tar -czf "$ARCHIVE_FULL" -C "$BACKUP_DIR" . || die "Ошибка при создании архива"
ARCHIVE_BYTES=$(stat -c%s "$ARCHIVE_FULL" 2>/dev/null || echo "unknown")
log_info "Размер архива: ${ARCHIVE_BYTES} байт"

# Поиск FTP-сервера и загрузка
log_info "Сканирование сети на наличие FTP-сервера..."
UPLOADED=0

for (( host_addr = FIRST_HOST; host_addr <= LAST_HOST; host_addr++ )); do
    HOST_IP=$(int2ip "$host_addr")

    if check_ftp_port "$HOST_IP"; then
        log_info "FTP-сервер обнаружен: $HOST_IP"
        log_info "Загрузка архива на $HOST_IP..."

        if curl -sS --connect-timeout "$UPLOAD_TIMEOUT" \
                -u "${FTP_LOGIN}:${FTP_PASSWORD}" \
                -T "$ARCHIVE_FULL" \
                "ftp://${HOST_IP}/" 2>&1; then
            log_info "Архив успешно загружен на $HOST_IP"
            rm -f "$ARCHIVE_FULL"
            UPLOADED=1
            break
        else
            log_error "Не удалось загрузить на $HOST_IP, продолжаю поиск..."
        fi
    fi
done

if (( UPLOADED == 0 )); then
    die "FTP-сервер не обнаружен в сети. Архив сохранён локально: $ARCHIVE_FULL"
fi

log_info "Резервное копирование выполнено успешно"
exit 0
