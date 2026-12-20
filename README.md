# Администрирование серверов — Лабораторные работы

**Студент:** Пискунов Д.А.

**Группа:** ИКС-23-1б

---

## Содержание

| № | Работа | Описание | Стек |
| :-: | --- | --- | --- |
| 1 | [Резервное копирование на FTP](./lab1-backup) | Shell-скрипт бэкапа с автообнаружением FTP-сервера в подсети, запуск по расписанию | `Bash` `systemd timer` `cron` `FTP` `nc` |
| 2 | [Мониторинг: ps vs eBPF](./lab2-ps-ebpf) | Экспериментальное подтверждение потерь polling-утилит при мониторинге короткоживущих процессов | `Bash` `ps` `bpftrace` `eBPF` |
| 3 | [Конвейер eBPF → Prometheus → Grafana](./lab3-ebpf-monitoring) | Полный pipeline: BCC-экспортёр с 6 счётчиками ядра, Prometheus и Grafana в Docker | `Python` `BCC/eBPF` `prometheus_client` `Docker` `Prometheus` `Grafana` |

---

## Краткое описание

### ЛР №1 — Резервное копирование

Скрипт `ftp_backup.sh` принимает абсолютный путь к каталогу и адрес подсети, находит первый доступный FTP-сервер путём сканирования адресов (через `nc -z`), архивирует содержимое каталога (tar.gz без полного пути) и загружает на сервер. Поддерживает два формата задания сети: `IP/префикс` и `IP маска`. Настроен автоматический запуск через cron и systemd timer.

### ЛР №2 — ps против eBPF

Два скрипта работают параллельно: polling-мониторинг через `ps` и событийный мониторинг через `bpftrace` (tracepoint `sys_enter_execve`). В idle-режиме результаты согласованы, при наличии короткоживущих процессов (`/bin/true` в цикле) polling пропускает значительную долю событий — процессы живут между снимками.

### ЛР №3 — eBPF-мониторинг

Python-экспортёр на BCC собирает 6 счётчиков ядра (форки, disk I/O, context switches, TCP connections, network packets, VFS bytes) и отдаёт через `prometheus_client` на порту 9437. Prometheus скрапит экспортёр каждые 5 секунд. Grafana визуализирует 8 панелей на дашборде с автообновлением.

---

## Структура репозитория

```
.
├── README.md                          # этот файл
├── lab1-backup/
│   ├── README.md                      # отчёт ЛР №1
│   ├── ftp_backup.sh                  # основной скрипт
│   ├── ftp-backup.service             # systemd service
│   └── ftp-backup.timer               # systemd timer
├── lab2-ps-ebpf/
│   ├── README.md                      # отчёт ЛР №2
│   ├── snapshot_monitor.sh            # polling через ps
│   ├── process_storm.sh               # генератор нагрузки
│   ├── compare_idle.sh                # сравнение без нагрузки
│   └── compare_loaded.sh             # сравнение с нагрузкой
└── lab3-ebpf-monitoring/
    ├── README.md                      # отчёт ЛР №3
    ├── docker-compose.yml             # Prometheus + Grafana
    ├── exporter/
    │   └── kernel_exporter.py         # eBPF-экспортёр
    ├── config/
    │   ├── prometheus.yml
    │   └── grafana/
    │       ├── provisioning/
    │       └── dashboards/
    │           └── kernel-monitor.json
    └── scripts/
        ├── start_exporter.sh
        └── loadgen.sh
```
