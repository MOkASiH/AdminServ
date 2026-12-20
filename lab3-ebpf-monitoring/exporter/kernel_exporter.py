#!/usr/bin/env python3
"""
eBPF-экспортёр метрик для Prometheus.
Собирает счётчики ядра через BCC и отдаёт их через prometheus_client.

Автор: Пискунов Д.А., ИКС-23-1б (ЛР №3)
Запуск: sudo python3 kernel_exporter.py
"""

import ctypes as ct
import signal
import sys
import time

from bcc import BPF
from prometheus_client import CounterMetricFamily, REGISTRY, start_http_server

EXPORTER_PORT = 9437

# ---------- BPF-программа ----------

BPF_SOURCE = r"""
#include <uapi/linux/ptrace.h>

/* Счётчик форков процессов */
BPF_HASH(cnt_forks, u32, u64, 1);

/* Байты дискового ввода-вывода: key 0 = read, key 1 = write */
BPF_HASH(cnt_disk_io, u32, u64, 2);

/* Переключения контекста */
BPF_HASH(cnt_ctx_switches, u32, u64, 1);

/* Новые TCP-соединения (переход в ESTABLISHED) */
BPF_HASH(cnt_tcp_conn, u32, u64, 1);

/* Сетевые пакеты: key 0 = rx, key 1 = tx */
BPF_HASH(cnt_net_pkts, u32, u64, 2);

/* VFS read/write байты */
BPF_HASH(cnt_vfs_rw, u32, u64, 2);

/* ---- Обработчики tracepoints ---- */

TRACEPOINT_PROBE(sched, sched_process_fork) {
    u32 z = 0;
    u64 *val = cnt_forks.lookup(&z);
    if (val) { lock_xadd(val, 1); }
    return 0;
}

TRACEPOINT_PROBE(block, block_rq_issue) {
    u32 key;
    char direction = args->rwbs[0];
    if (direction == 'R')      key = 0;
    else if (direction == 'W') key = 1;
    else return 0;
    u64 *val = cnt_disk_io.lookup(&key);
    if (val) { lock_xadd(val, args->bytes); }
    return 0;
}

TRACEPOINT_PROBE(sched, sched_switch) {
    u32 z = 0;
    u64 *val = cnt_ctx_switches.lookup(&z);
    if (val) { lock_xadd(val, 1); }
    return 0;
}

TRACEPOINT_PROBE(sock, inet_sock_set_state) {
    /* TCP_ESTABLISHED = 1 */
    if (args->newstate == 1 && args->oldstate != 1) {
        u32 z = 0;
        u64 *val = cnt_tcp_conn.lookup(&z);
        if (val) { lock_xadd(val, 1); }
    }
    return 0;
}

TRACEPOINT_PROBE(net, net_dev_queue) {
    u32 key = 1; /* tx */
    u64 *val = cnt_net_pkts.lookup(&key);
    if (val) { lock_xadd(val, 1); }
    return 0;
}

TRACEPOINT_PROBE(net, netif_receive_skb) {
    u32 key = 0; /* rx */
    u64 *val = cnt_net_pkts.lookup(&key);
    if (val) { lock_xadd(val, 1); }
    return 0;
}

/* ---- kretprobes для VFS ---- */

int kret_vfs_read(struct pt_regs *ctx) {
    long bytes = PT_REGS_RC(ctx);
    if (bytes > 0) {
        u32 key = 0;
        u64 *val = cnt_vfs_rw.lookup(&key);
        if (val) { lock_xadd(val, (u64)bytes); }
    }
    return 0;
}

int kret_vfs_write(struct pt_regs *ctx) {
    long bytes = PT_REGS_RC(ctx);
    if (bytes > 0) {
        u32 key = 1;
        u64 *val = cnt_vfs_rw.lookup(&key);
        if (val) { lock_xadd(val, (u64)bytes); }
    }
    return 0;
}
"""


# ---------- Коллектор метрик ----------

class KernelMetricsCollector:
    """Пользовательский коллектор для prometheus_client.
    Читает eBPF maps при каждом scrape-запросе."""

    def __init__(self, bpf_obj):
        self._bpf = bpf_obj

    def _get_counter(self, map_name, key):
        """Получить значение счётчика из BPF_HASH по ключу."""
        bpf_map = self._bpf[map_name]
        for k, v in bpf_map.items():
            if k.value == key:
                return int(v.value)
        return 0

    def collect(self):
        """Генерация метрик в формате Prometheus."""

        # 1. Форки процессов
        yield CounterMetricFamily(
            "kernel_process_forks_total",
            "Общее количество созданных процессов (tracepoint sched:sched_process_fork)",
            value=self._get_counter("cnt_forks", 0),
        )

        # 2. Дисковый ввод-вывод
        disk_metric = CounterMetricFamily(
            "kernel_disk_bytes_total",
            "Байты, переданные через блочный слой (tracepoint block:block_rq_issue)",
            labels=["direction"],
        )
        disk_metric.add_metric(["read"], self._get_counter("cnt_disk_io", 0))
        disk_metric.add_metric(["write"], self._get_counter("cnt_disk_io", 1))
        yield disk_metric

        # 3. Переключения контекста
        yield CounterMetricFamily(
            "kernel_context_switches_total",
            "Переключения контекста планировщика (tracepoint sched:sched_switch)",
            value=self._get_counter("cnt_ctx_switches", 0),
        )

        # 4. TCP-соединения
        yield CounterMetricFamily(
            "kernel_tcp_established_total",
            "Переходы TCP в состояние ESTABLISHED (tracepoint sock:inet_sock_set_state)",
            value=self._get_counter("cnt_tcp_conn", 0),
        )

        # 5. Сетевые пакеты
        net_metric = CounterMetricFamily(
            "kernel_net_packets_total",
            "Сетевые пакеты на уровне устройства (tracepoints net:net_dev_queue/netif_receive_skb)",
            labels=["direction"],
        )
        net_metric.add_metric(["rx"], self._get_counter("cnt_net_pkts", 0))
        net_metric.add_metric(["tx"], self._get_counter("cnt_net_pkts", 1))
        yield net_metric

        # 6. VFS чтение/запись
        vfs_metric = CounterMetricFamily(
            "kernel_vfs_bytes_total",
            "Байты через VFS (kretprobe vfs_read/vfs_write)",
            labels=["operation"],
        )
        vfs_metric.add_metric(["read"], self._get_counter("cnt_vfs_rw", 0))
        vfs_metric.add_metric(["write"], self._get_counter("cnt_vfs_rw", 1))
        yield vfs_metric


# ---------- Точка входа ----------

def init_maps(bpf):
    """Предварительная инициализация ключей в eBPF maps.
    Без этого lookup в BPF-хендлерах всегда возвращает NULL."""
    map_keys = {
        "cnt_forks": [0],
        "cnt_disk_io": [0, 1],
        "cnt_ctx_switches": [0],
        "cnt_tcp_conn": [0],
        "cnt_net_pkts": [0, 1],
        "cnt_vfs_rw": [0, 1],
    }
    for map_name, keys in map_keys.items():
        for key in keys:
            bpf[map_name][ct.c_uint32(key)] = ct.c_uint64(0)


def main():
    print("[*] Компиляция BPF-программы...", flush=True)
    bpf = BPF(text=BPF_SOURCE)

    # Подключаем kretprobes
    bpf.attach_kretprobe(event="vfs_read", fn_name="kret_vfs_read")
    bpf.attach_kretprobe(event="vfs_write", fn_name="kret_vfs_write")

    # Инициализируем ключи
    init_maps(bpf)

    # Регистрируем коллектор и запускаем HTTP-сервер
    REGISTRY.register(KernelMetricsCollector(bpf))
    start_http_server(EXPORTER_PORT)
    print(f"[*] Экспортёр запущен на порту {EXPORTER_PORT}", flush=True)
    print(f"[*] Эндпоинт метрик: http://localhost:{EXPORTER_PORT}/metrics", flush=True)

    # Обработка завершения
    def shutdown(signum, frame):
        print("\n[*] Остановка экспортёра...", flush=True)
        sys.exit(0)

    signal.signal(signal.SIGINT, shutdown)
    signal.signal(signal.SIGTERM, shutdown)

    # Основной цикл
    while True:
        time.sleep(30)


if __name__ == "__main__":
    main()
