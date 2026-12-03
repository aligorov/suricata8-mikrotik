# suricata8-mikrotik

Автономный установщик **Suricata 8.0** (+ опционально **EveBox SQLite** и **CrowdSec Engine**) для **x64 Linux VM** и **Proxmox VE LXC (CT)** в связке с **MikroTik RouterOS 7** и [`mikrotik-mcp-server`](https://github.com/aligorov/mikrotik-mcp-server).

---

## Быстрый старт (одна команда)

### 1. Proxmox VE LXC (CT) или KVM VM на Ubuntu 24.04 / 26.04 / Debian 13 (Нативно, без Docker)
Рекомендуемый вариант для **PVE LXC CT** (`ubuntu-24.04-standard`, `ubuntu-26.04-standard` или Debian 13):
ставятся нативные пакеты и `systemd`-сервисы (**Suricata 8** из `ppa:oisf/suricata-stable` + **EveBox SQLite** + **CrowdSec Engine** без локального firewall-bouncer):

```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  -i eth1 --mode native --with-evebox --with-crowdsec
```

> На **Ubuntu 26.04 (`resolute`)** Suricata 8 ставится напрямую из `ppa:oisf/suricata-stable`, а для CrowdSec скрипт проверяет наличие пакета в `resolute` и при необходимости автоматически переключает источник PackageCloud на совместимую ветку `noble`.

### 2. Полный NSM-стек в Docker Compose (KVM VM / Debian 12 Bookworm)
Подходит для **Ubuntu 22.04/24.04/26.04** и **Debian 12/13** (на Debian 12 в `bookworm-backports` есть только Suricata 7, поэтому `--mode auto` сам выбирает `jasonish/suricata:8.0`):

```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  -i ens19 --mode docker --with-evebox --with-crowdsec
```

### 3. Удалённый роутер через VXLAN (вместо TZSP)
```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | sudo bash -s -- \
  --mode native --vxlan-remote 10.10.20.1 --vxlan-vni 100 --with-evebox --with-crowdsec
```

### Предпросмотр без изменений (`--dry-run`)
```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/install.sh | bash -s -- \
  -i eth1 --mode native --with-evebox --with-crowdsec --dry-run
```

---

## Что настраивается автоматически

1. **Suricata 8.0:**
   - Включены `ja4-fingerprints=yes`, `ja3-fingerprints=yes`, декодеры `quic`, `http`, `dns`, `tls`, `ssh`, `flow`, `anomaly`.
   - `flow.memcap`, `stream.memcap` и `stream.reassembly.memcap` подбираются автоматически по объёму RAM хоста (`/proc/meminfo`).
   - Правила **ET Open** скачиваются через `suricata-update`, конфиг проверяется через `suricata -T` до запуска сервиса.
   - Настраивается ежедневное обновление правил через systemd timer (`03:15`) и ротация логов с `SIGHUP`.
2. **Определение LXC (CT) и сетевой тюнинг:**
   - На VM и **Privileged CT** создаётся `suricata-nic-tune@<iface>.service` (`promisc on`, отключение `gro`, `lro`, `tso`, `gso`, `rxvlan`, `txvlan` через `ethtool`).
   - В **Unprivileged LXC** скрипт автоматически пропускает недоступные вызовы `ethtool` внутри CT и выводит команды настройки для PVE-хоста.
3. **Опционально EveBox (`--with-evebox`):**
   - В `native` — `evebox` из `evebox.org/files/debian` (`EVEBOX_OPTS="-c /etc/evebox/evebox.yaml"`), добавление пользователя `evebox` в группы `suricata`/`adm`, SQLite с retention по умолчанию 7 дней, бинд на `127.0.0.1:5636`.
   - В `docker` — `jasonish/evebox:latest` с тем же SQLite-конфигом.
4. **Опционально CrowdSec (`--with-crowdsec`):**
   - В `native` и `docker` — только движок CrowdSec + коллекция `crowdsecurity/suricata` (без локального firewall-bouncer, так как блокировкой управляет MikroTik).
   - При передаче `--ingest-url` и `--ingest-token-file` сразу настраивает `notifications/http.yaml` и `profiles.yaml` для отправки подтверждённых алертов в `mikrotik-mcp-server`.

---

## Настройка Proxmox VE (PVE) для LXC CT

1. **Шаблон и ресурсы CT:** `ubuntu-24.04-standard` или `ubuntu-26.04-standard`, `2–4 vCPU`, `4+ GB RAM`, 2 сетевых интерфейса (`eth0` — управление с IP, `eth1` — чистый SPAN-порт **без IP** и с выключенным Firewall). Предпочтителен **Privileged CT** (`Unprivileged: No`).
2. **Бридж SPAN на PVE-хосте (`/etc/network/interfaces`):** отключите MAC learning на порту бриджа (иначе Linux bridge режет чужой unicast) и hardware offloads на физическом SPAN-порту:
   ```text
   auto vmbr1
   iface vmbr1 inet manual
           bridge-ports enp2s0
           bridge-stp off
           bridge-fd 0
           up ip link set dev enp2s0 promisc on
           up ethtool -K enp2s0 gro off lro off tso off gso off || true
           up ip link set dev enp2s0 learning off
   ```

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
| `--vxlan-local <ip>` | — | Локальный IP VTEP на хосте (опционально) |
| `--vxlan-vni <id>` | `100` | VNI для VXLAN |
| `--vxlan-port <port>` | `4789` | UDP-порт VXLAN |
| `--no-offload-service` | выкл | Не создавать systemd-юнит отключения NIC offloads |
| `--allow-non-x64` | выкл | Разрешить запуск не на `x86_64` |
| `--dry-run` | выкл | Вывести план действий без изменений на диске |

---

## Настройка стороны MikroTik RouterOS 7

* **Рекомендуется (в одной L2-сети / одном гипервизоре):** аппаратный **Switch Port Mirroring** (`/interface/ethernet/switch`) или зеркало порта vSwitch гипервизора **до NAT** (со стороны LAN/bridge), чтобы не отключать `FastTrack` и `L3HW` и видеть реальные внутренние IP.
* **Удалённый роутер:** VXLAN до сенсора вместо TZSP (на стандартном MTU 1500 TZSP фрагментируется и теряет TCP-сессии):
  ```rsc
  /interface/vxlan/add name=vxlan-suricata vni=100 remote-ip=<SENSOR_IP> port=4789
  ```

---

## Проверка после установки

```bash
# Проверка оффлоадов на интерфейсе захвата
ethtool -k eth1 | grep -E 'generic-receive|large-receive'

# Native (Ubuntu 24.04 / 26.04 / PVE CT)
systemctl status suricata evebox crowdsec
journalctl -u evebox -n 40 | grep -i password
cscli metrics && cscli alerts list

# Docker-режим
docker compose -f /opt/suricata-sensor/docker-compose.yml ps
docker logs evebox | grep -i password

# Тестовый алерт из сегмента за зеркалом
curl -fsSL http://testmyids.com
```


## Подключение к `mikrotik-mcp-gateway` в 1 команду

На сенсоре с установленными Suricata и CrowdSec выполните:

```bash
curl -fsSL https://raw.githubusercontent.com/aligorov/suricata8-mikrotik/main/connect-mcp.sh | sudo bash -s -- http://192.168.200.2:3000 <INGEST_TOKEN>
```

Скрипт сам проверит `/healthz`, настроит `/etc/crowdsec/notifications/http.yaml` (`chmod 600`), подключит `http_default` в `/etc/crowdsec/profiles.yaml`, перезапустит `crowdsec` и выполнит тестовую отправку `cscli notifications test http_default`.
