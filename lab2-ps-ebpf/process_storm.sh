#!/usr/bin/env bash
# process_storm.sh — генератор короткоживущих процессов
# Создаёт максимальное количество fork+exec за единицу времени
# Каждый процесс живёт < 1 мс (выполняет /bin/true)
# Автор: Пискунов Д.А., ИКС-23-1б (ЛР №2)

set -uo pipefail

DURATION="${1:-10}"
proc_count=0
end_time=$(( SECONDS + DURATION ))

while (( SECONDS < end_time )); do
    /bin/true
    (( proc_count++ ))
done

echo "========================================="
echo "  Генератор нагрузки"
echo "========================================="
echo "Время работы (сек):               $DURATION"
echo "Создано короткоживущих процессов: $proc_count"
echo "========================================="
