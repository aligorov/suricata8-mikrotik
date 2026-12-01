# suricata8-mikrotik

Автономный установщик **Suricata 8.0** (+ опционально **EveBox SQLite** и **CrowdSec Engine**) для выделенной **x64 Linux VM** в связке с **MikroTik RouterOS 7** и [`mikrotik-mcp-server`](https://github.com/aligorov/mikrotik-mcp-server).

---

## Быстрый старт (одна команда)

### 1. Полный NSM-стек на x64 VM (Suricata 8 + EveBox SQLite + CrowdSec)
Подходит для **Ubuntu 22.04/24.04+** и **Debian 12/13** (через Docker Compose):

```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  -i ens19 --mode docker --with-evebox --with-crowdsec
```

### 2. Нативная установка Suricata 8 (без Docker)
Работает на **Ubuntu 22.04/24.04+** (`ppa:oisf/suricata-stable`) и **Debian 13 Trixie** (`trixie-backports`):

```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  -i ens19 --mode native
```

> **Почему на Debian 12 используется Docker?** В `bookworm-backports` доступна только Suricata 7.x, поэтому в режиме `--mode auto` скрипт на Debian 12 автоматически выбирает `jasonish/suricata:8.0`.

### 3. Удалённый роутер через VXLAN (вместо TZSP)
```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  --mode docker --vxlan-remote 10.10.20.1 --vxlan-vni 100 --with-evebox --with-crowdsec
```

### Предпросмотр без изменений (`--dry-run`)
```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | bash -s -- \
  -i ens19 --mode docker --with-evebox --with-crowdsec --dry-run
```

---

## Что настраивается автоматически

1. **Suricata 8.0:**
   - Включены `ja4-fingerprints=yes`, `ja3-fingerprints=yes`, декодеры `quic`, `http`, `dns`, `tls`, `ssh`, `flow`, `anomaly`.
   - `flow.memcap`, `stream.memcap` и `stream.reassembly.memcap` подбираются автоматически по объёму RAM хоста (`/proc/meminfo`).
   - Правила **ET Open** скачиваются через `suricata-update`, конфиг проверяется через `suricata -T` до запуска сервиса.
   - Настраивается ежедневное обновление правил через systemd timer (`03:15`) и ротация логов с `SIGHUP`.
2. **Сетевой тюнинг (`suricata-nic-tune@<iface>.service`):**
   - Поднимает интерфейс захвата в `promisc on` и отключает `gro`, `lro`, `tso`, `gso`, `rxvlan`, `txvlan` через `ethtool`, чтобы NIC не склеивал пакеты > 1500 байт перед `AF_PACKET`.
3. **Опционально EveBox (`--with-evebox`):**
   - `jasonish/evebox:latest` со встроенным SQLite (`retention.days: 7`) и REST API / Web UI на `127.0.0.1:5636`.
4. **Опционально CrowdSec (`--with-crowdsec`):**
   - `crowdsecurity/crowdsec:latest` с коллекцией `crowdsecurity/suricata` и привязкой к `eve.json`.
   - При передаче `--ingest-url` и `--ingest-token-file` сразу настраивает `notification-http` и `profiles.yaml` для отправки подтверждённых алертов в `mikrotik-mcp-server`.

---

## Все параметры `install.sh`

| Флаг | По умолчанию | Описание |
| :--- | :--- | :--- |
| `-i, --iface <name>` | авто (если 1 NIC) | Интерфейс захвата трафика (`ens19`, `eth1`, `vxlan100`) |
| `--mode <auto\|native\|docker>` | `auto` | Режим установки |
| `--home-net <cidr>` | `[192.168.0.0/16,10.0.0.0/8,172.16.0.0/12]` | Переменная `HOME_NET` в Suricata |
| `--stack-dir <path>` | `/opt/suricata-sensor` | Каталог Docker Compose стека |
| `--with-evebox` | выкл | Поднять EveBox (SQLite + UI/REST API) |
| `--evebox-bind <ip>` | `127.0.0.1` | IP привязки порта EveBox |
| `--evebox-port <port>` | `5636` | Порт EveBox |
| `--evebox-days <days>` | `7` | Срок хранения событий в SQLite (дней) |
| `--with-crowdsec` | выкл | Поднять CrowdSec Engine |
| `--ingest-url <url>` | — | URL вебхука (например `http://<mcp>:3000/api/ingest/alerts`) |
| `--ingest-token-file <path>` | — | Путь к файлу с Bearer-токеном для `http.yaml` |
| `--vxlan-remote <ip>` | — | IP удалённого MikroTik для зеркала через VXLAN |
| `--vxlan-local <ip>` | — | Локальный IP VTEP на VM (опционально) |
| `--vxlan-vni <id>` | `100` | VNI для VXLAN |
| `--vxlan-port <port>` | `4789` | UDP-порт VXLAN |
| `--no-offload-service` | выкл | Не создавать systemd-юнит отключения NIC offloads |
| `--allow-non-x64` | выкл | Разрешить запуск не на `x86_64` |
| `--dry-run` | выкл | Вывести план действий без изменений на диске |

---

## Настройка стороны MikroTik RouterOS 7

* **Рекомендуется (в одной L2-сети / одном гипервизоре):** аппаратный **Switch Port Mirroring** (`/interface/ethernet/switch`) или зеркало порта vSwitch гипервизора **до NAT** (со стороны LAN/bridge), чтобы не отключать `FastTrack` и `L3HW` и видеть реальные внутренние IP.
* **Удалённый роутер:** VXLAN до x64 VM вместо TZSP (на стандартном MTU 1500 TZSP фрагментируется и теряет TCP-сессии):
  ```rsc
  /interface/vxlan/add name=vxlan-suricata vni=100 remote-ip=<VM_IP> port=4789
  ```

---

## Проверка после установки

```bash
# Проверка оффлоадов на интерфейсе захвата
ethtool -k ens19 | grep -E 'generic-receive|large-receive'

# Docker-режим
docker compose -f /opt/suricata-sensor/docker-compose.yml ps
docker logs evebox | grep -i password

# Тестовый алерт из сегмента за зеркалом
curl -fsSL http://testmyids.com
```
