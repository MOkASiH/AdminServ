#!/usr/bin/env bash
# compare_loaded.sh — сравнение ps и bpftrace С нагрузкой
# Одновременно: bpftrace + ps + генератор короткоживущих процессов
# Автор: Пискунов Д.А., ИКС-23-1б (ЛР №2, часть 3 — с нагрузкой)

set -uo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Требуется root: sudo $0 [длительность_сек]" >&2
    exit 1
fi

SECS="${1:-10}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_DIR="${SCRIPT_DIR}/results_loaded"
mkdir -p "$OUTPUT_DIR"

# bpftrace-программа
BPF_PROG="tracepoint:syscalls:sys_enter_execve { @total_execve = count(); } interval:s:${SECS} { exit(); }"

echo ">>> Запуск bpftrace (фоновый процесс)..."
bpftrace -e "$BPF_PROG" > "${OUTPUT_DIR}/bpftrace_raw.txt" 2>&1 &
BPF_PID=$!

# Ждём attaching
attempts=0
while (( attempts < 200 )); do
    if grep -q 'Attaching' "${OUTPUT_DIR}/bpftrace_raw.txt" 2>/dev/null; then
        break
    fi
    sleep 0.05
    (( attempts++ ))
done

# Запускаем генератор нагрузки
echo ">>> Запуск генератора короткоживущих процессов..."
bash "${SCRIPT_DIR}/process_storm.sh" "$SECS" > "${OUTPUT_DIR}/storm_result.txt" &
STORM_PID=$!

# Запускаем polling
echo ">>> Запуск polling-мониторинга (ps)..."
bash "${SCRIPT_DIR}/snapshot_monitor.sh" "$SECS" > "${OUTPUT_DIR}/ps_result.txt"

# Ждём все фоновые процессы
wait "$STORM_PID" 2>/dev/null
wait "$BPF_PID" 2>/dev/null

echo ""
echo "========== РЕЗУЛЬТАТЫ (С НАГРУЗКОЙ) =========="
echo ""
echo "--- ps (polling) ---"
cat "${OUTPUT_DIR}/ps_result.txt"
echo ""
echo "--- Генератор нагрузки ---"
cat "${OUTPUT_DIR}/storm_result.txt"
echo ""
echo "--- bpftrace (eBPF) ---"
cat "${OUTPUT_DIR}/bpftrace_raw.txt"
echo ""
echo "================================================"
