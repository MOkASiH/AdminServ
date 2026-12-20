#!/bin/bash
# loadgen.sh — генератор нагрузки для тестирования дашборда
# Создаёт форки, дисковый I/O, сетевой трафик
# Автор: Пискунов Д.А., ИКС-23-1б

set -uo pipefail

DURATION="${1:-60}"
echo "[*] Генерация нагрузки на ${DURATION} секунд..."

end_time=$(( SECONDS + DURATION ))

while (( SECONDS < end_time )); do
    # Форки процессов
    for i in $(seq 1 25); do
        /bin/true &
    done
    wait

    # Дисковый ввод-вывод
    dd if=/dev/zero of=/tmp/loadtest_data bs=1M count=4 oflag=dsync 2>/dev/null
    dd if=/tmp/loadtest_data of=/dev/null bs=1M 2>/dev/null
    rm -f /tmp/loadtest_data

    # Сетевая активность
    curl -sf http://localhost:9090/-/healthy > /dev/null 2>&1 || true

    sleep 1
done

echo "[+] Генерация нагрузки завершена"
