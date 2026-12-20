# Лабораторная работа №3

## Конвейер мониторинга: eBPF → Prometheus → Grafana

**Выполнил:** Пискунов Д.А., группа ИКС-23-1б

**ОС:** Ubuntu Server 22.04 LTS, ядро 5.15.0-91-generic

---

## 1. Цель работы

Построить полный стек мониторинга системных событий:

1. Сбор метрик непосредственно из ядра через eBPF (BCC).
2. Доставка метрик в Prometheus через кастомный экспортёр на `prometheus_client`.
3. Визуализация на дашборде Grafana в Docker-контейнерах.

---

## 2. Архитектура

Выбран **вариант A** — кастомная интеграция (универсальные экспортёры не используются):

```
┌─────────────────── Хост (Ubuntu 22.04) ──────────────────────┐
│                                                                │
│   Ядро Linux                                                   │
│     ├── tracepoint: sched:sched_process_fork                   │
│     ├── tracepoint: block:block_rq_issue                       │
│     ├── tracepoint: sched:sched_switch                         │
│     ├── tracepoint: sock:inet_sock_set_state                   │
│     ├── tracepoint: net:net_dev_queue / netif_receive_skb      │
│     └── kretprobe: vfs_read / vfs_write                        │
│              │                                                 │
│              ▼                                                 │
│        eBPF maps (BPF_HASH, атомарные счётчики)                │
│              │                                                 │
│   kernel_exporter.py (BCC + prometheus_client)                 │
│              │ HTTP :9437/metrics                               │
└──────────────┼─────────────────────────────────────────────────┘
               │ host.docker.internal (host-gateway)
┌──────────────┼──────── Docker ────────────────────────────────┐
│              ▼                                                 │
│   Prometheus :9090  (scrape каждые 5с, TSDB)                   │
│        │                                                       │
│        ▼                                                       │
│   Grafana :3000  (дашборд «ЛР №3», 8 панелей, refresh 5с)      │
└────────────────────────────────────────────────────────────────┘
```

---

## 3. Метрики eBPF

Реализовано **6 счётчиков** (8 серий метрик с labels):

| Метрика | Источник | Описание |
| --- | --- | --- |
| `kernel_process_forks_total` | `sched:sched_process_fork` | Созданные процессы |
| `kernel_disk_bytes_total{direction}` | `block:block_rq_issue` | Байты блочного I/O (read/write) |
| `kernel_context_switches_total` | `sched:sched_switch` | Переключения контекста |
| `kernel_tcp_established_total` | `sock:inet_sock_set_state` | Новые TCP-соединения |
| `kernel_net_packets_total{direction}` | `net:net_dev_queue` / `netif_receive_skb` | Сетевые пакеты (rx/tx) |
| `kernel_vfs_bytes_total{operation}` | kretprobe `vfs_read` / `vfs_write` | Байты через VFS (read/write) |

Все счётчики — монотонные `BPF_HASH` с атомарным инкрементом (`lock_xadd`).

---

## 4. Реализация экспортёра

Файл: `exporter/kernel_exporter.py`

Ключевые особенности:

- **Кастомный коллектор** `KernelMetricsCollector` регистрируется в `REGISTRY` — значения читаются из eBPF maps при каждом scrape-запросе.
- **Инициализация ключей** — BPF-программа использует только `lookup`, поэтому ключи создаются из Python при старте (иначе счётчики всегда нулевые).
- **Атомарность** — `lock_xadd` гарантирует корректность при параллельных событиях на разных CPU.
- **Обработка сигналов** — SIGINT/SIGTERM корректно завершают процесс.

---

## 5. Инфраструктура Docker

### docker-compose.yml

Два сервиса:

- **Prometheus** (v2.51.2) — скрапит экспортёр на хосте через `host.docker.internal:9437`.
- **Grafana** (v10.4.2) — datasource и дашборд provisioned автоматически.

Особенности:

- `extra_hosts: host-gateway` — доступ из контейнера к хостовому экспортёру.
- Именованные volumes для персистентности данных.
- Выделенная Docker-сеть `monitoring_net`.
- `restart: unless-stopped` — стек переживает перезапуски.

### Prometheus (prometheus.yml)

```yaml
global:
  scrape_interval: 5s
  evaluation_interval: 5s
  scrape_timeout: 4s

scrape_configs:
  - job_name: 'prometheus-self'
    static_configs:
      - targets: ['localhost:9090']
  - job_name: 'ebpf-kernel-exporter'
    static_configs:
      - targets: ['host.docker.internal:9437']
```

### Grafana

Provisioning:

- Datasource Prometheus (`datasource.yml`) — автоматически подключается.
- Dashboard provider (`dashboard.yml`) — загружает JSON из каталога.
- Дашборд `kernel-monitor.json` — 8 панелей, автообновление 5 секунд.

---

## 6. Дашборд Grafana

8 панелей:

| № | Панель | Тип | PromQL |
| --- | --- | --- | --- |
| 1 | Создание процессов (forks/с) | timeseries | `rate(kernel_process_forks_total[1m])` |
| 2 | Переключения контекста/с | timeseries | `rate(kernel_context_switches_total[1m])` |
| 3 | Диск: чтение/запись (байт/с) | timeseries | `rate(kernel_disk_bytes_total[1m])` |
| 4 | VFS: чтение/запись (байт/с) | timeseries | `rate(kernel_vfs_bytes_total[1m])` |
| 5 | Новые TCP-соединения/с | timeseries | `rate(kernel_tcp_established_total[1m])` |
| 6 | Сетевые пакеты (rx/tx в секунду) | timeseries | `rate(kernel_net_packets_total[1m])` |
| 7 | Итого: процессов создано | stat | `kernel_process_forks_total` |
| 8 | Итого: TCP-соединений | stat | `kernel_tcp_established_total` |

---

## 7. Запуск и проверка

### Установка зависимостей

```bash
sudo apt install python3-bpfcc python3-prometheus-client \
                 docker.io docker-compose-plugin
sudo apt install linux-headers-$(uname -r)
```

### Запуск стека

```bash
# 1. Экспортёр (от root)
sudo bash scripts/start_exporter.sh

# 2. Docker-контейнеры
docker compose up -d

# 3. (Опционально) Генератор нагрузки
bash scripts/loadgen.sh 120
```

### Проверка

1. **Экспортёр:**

   ```bash
   curl -s localhost:9437/metrics | grep kernel_
   ```

   Выводит все метрики в формате Prometheus (`# HELP`, `# TYPE`, значения).

2. **Prometheus:**
   - Targets: `http://localhost:9090/targets` — оба UP.
   - Запрос: `rate(kernel_disk_bytes_total[1m])` — возвращает данные.
3. **Grafana:**
   - Дашборд: `http://localhost:3000/d/lab3-kernel-monitor`
   - Все 8 панелей отображают данные, автообновление работает.

---

## 8. Проблемы и решения

| Проблема | Решение |
| --- | --- |
| `bcc: unable to find kernel headers` | `sudo apt install linux-headers-$(uname -r)` |
| Счётчики всегда нулевые | Инициализация ключей в Python при старте |
| `Permission denied` на `/tmp/*.log` | `rm -f` лога перед запуском (fs.protected_regular) |
| Контейнер не видит хост | `extra_hosts: host-gateway` в docker-compose |

---

## 9. Выводы

1. Построен end-to-end конвейер **eBPF → Prometheus → Grafana**: 6 счётчиков ядра (8 серий) собираются BCC, отдаются через `prometheus_client`, визуализируются на дашборде из 8 панелей.

2. Инфраструктура контейнеризована (docker-compose: Prometheus + Grafana, volumes, host-gateway).

3. Освоены: tracepoints и kretprobes BCC, атомарные счётчики в eBPF maps, кастомные коллекторы prometheus_client, scrape-модель Prometheus, PromQL `rate()`, provisioning Grafana.

4. Дашборд отображает данные непрерывно (refresh 5с), что подтверждает работоспособность всего стека.

---

## 10. Структура файлов

```
lab3-ebpf-monitoring/
├── docker-compose.yml
├── exporter/
│   └── kernel_exporter.py
├── config/
│   ├── prometheus.yml
│   └── grafana/
│       ├── provisioning/
│       │   ├── datasources/datasource.yml
│       │   └── dashboards/dashboard.yml
│       └── dashboards/
│           └── kernel-monitor.json
└── scripts/
    ├── start_exporter.sh
    └── loadgen.sh
```
