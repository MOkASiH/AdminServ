#!/usr/bin/env bash
# snapshot_monitor.sh — polling-мониторинг процессов через ps
# Собирает уникальные PID за заданный интервал времени
# Автор: Пискунов Д.А., ИКС-23-1б (ЛР №2, часть 1)

set -uo pipefail

DURATION="${1:-10}"
declare -A pids_seen
snapshots=0
end_time=$(( SECONDS + DURATION ))

while (( SECONDS < end_time )); do
    # Получаем PID всех пользовательских процессов (исключая kernel threads)
    while IFS= read -r line; do
        pid="${line%% *}"
        pids_seen["$pid"]=1
    done < <(ps -e -o pid=,comm= | grep -v '^\s*$' | awk '{
        # Фильтруем kernel threads (имена в квадратных скобках)
        cmd = $2
        if (substr(cmd, 1, 1) != "[") print $1
    }')
    (( snapshots++ ))
    sleep 0.05  # пауза между снимками
done

echo "========================================="
echo "  Результаты polling-мониторинга (ps)"
echo "========================================="
echo "Время наблюдения (сек):           $DURATION"
echo "Количество снимков:               $snapshots"
echo "Уникальных PID обнаружено:        ${#pids_seen[@]}"
echo "========================================="
