#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# ==============================================================================
# Suricata 8.0 Automated Installer for Dedicated x64 Linux Sensor VM
# Supports:
#   - Native OS install: Ubuntu (22.04/24.04+ via ppa:oisf/suricata-stable)
#                        Debian 13 Trixie (via trixie-backports)
#   - Docker Compose stack: Any Ubuntu/Debian x64 (incl. Debian 12 Bookworm)
#     using jasonish/suricata:8.0 (+ optional EveBox SQLite & CrowdSec Engine)
# ==============================================================================

RAW_ZERO="${0:-install.sh}"
SCRIPT_NAME="$(basename -- "$RAW_ZERO")"
if [[ "$SCRIPT_NAME" == "bash" || "$SCRIPT_NAME" == "-bash" || "$SCRIPT_NAME" == "sh" ]]; then
  SCRIPT_NAME="install.sh"
fi
readonly SCRIPT_NAME

MODE="auto"
CAPTURE_IFACE=""
HOME_NET="[192.168.0.0/16,10.0.0.0/8,172.16.0.0/12]"
STACK_DIR="/opt/suricata-sensor"
SURICATA_IMAGE="jasonish/suricata:8.0"
EVEBOX_IMAGE="jasonish/evebox:latest"
CROWDSEC_IMAGE="crowdsecurity/crowdsec:latest"

WITH_EVEBOX="false"
EVEBOX_BIND="127.0.0.1"
EVEBOX_PORT="5636"
EVEBOX_RETENTION_DAYS="7"

WITH_CROWDSEC="false"
INGEST_URL=""
INGEST_TOKEN_FILE=""

VXLAN_REMOTE=""
VXLAN_LOCAL=""
VXLAN_VNI="100"
VXLAN_PORT="4789"
VXLAN_IFACE=""

DISABLE_OFFLOADS="true"
ALLOW_NON_X64="false"
DRY_RUN="false"

OS_ID=""
OS_CODENAME=""
OS_PRETTY=""
HOST_RAM_MB=4096
FLOW_MEMCAP="256mb"
STREAM_MEMCAP="256mb"
REASSEMBLY_MEMCAP="512mb"

log()  { printf '[%s] [INFO] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
warn() { printf '[%s] [WARN] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
die()  { printf '[%s] [ERROR] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; exit 1; }

run_cmd() {
  if [[ "$DRY_RUN" == "true" ]]; then
    printf '[DRY-RUN]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

usage() {
  cat <<EOF
Usage: sudo ./$SCRIPT_NAME [OPTIONS]

Automated Suricata 8.0 installer for a dedicated x64 VM sensor (SPAN or VXLAN).

Core options:
  -i, --iface <name>          Capture interface (e.g. ens19, eth1, vxlan100).
                              Required if host has multiple non-loopback NICs.
      --mode <auto|native|docker>
                              Install mode (default: auto).
                              auto: native on Ubuntu/Debian 13; docker on Debian 12
                              or when --with-evebox / --with-crowdsec is set.
      --home-net <cidr_list>  Suricata HOME_NET (default: $HOME_NET)
      --dry-run               Print planned commands without modifying the host.
      --allow-non-x64         Allow running on non-x86_64 architectures.
  -h, --help                  Show this help and exit.

Docker NSM stack options (--mode docker):
      --stack-dir <path>      Docker Compose directory (default: $STACK_DIR)
      --with-evebox           Deploy EveBox (SQLite datastore + REST API/UI)
      --evebox-bind <ip>      Host bind IP for EveBox (default: $EVEBOX_BIND)
      --evebox-port <port>    Host port for EveBox (default: $EVEBOX_PORT)
      --evebox-days <days>    EveBox SQLite retention days (default: $EVEBOX_RETENTION_DAYS)
      --with-crowdsec         Deploy CrowdSec Engine (crowdsecurity/suricata)
      --ingest-url <url>      Optional mikrotik-mcp-gateway /api/ingest/alerts URL
      --ingest-token-file <p> Path to Bearer token file for CrowdSec http.yaml

Remote L3 VXLAN mirror options (alternative to TZSP):
      --vxlan-remote <ip>     Remote MikroTik router IP sending VXLAN frames
      --vxlan-local <ip>      Local VM IP for VXLAN VTEP (optional)
      --vxlan-vni <id>        VXLAN VNI (default: $VXLAN_VNI)
      --vxlan-port <port>     VXLAN UDP port (default: $VXLAN_PORT)

NIC tuning:
      --no-offload-service    Skip systemd unit disabling GRO/LRO/TSO/GSO + promisc

Examples:
  # 1. Native Suricata 8 on Ubuntu 24.04 with SPAN mirror on ens19
  sudo ./$SCRIPT_NAME -i ens19 --mode native

  # 2. Full x64 NSM stack (Suricata 8 + EveBox SQLite + CrowdSec) via Docker
  sudo ./$SCRIPT_NAME -i ens19 --mode docker --with-evebox --with-crowdsec

  # 3. Remote MikroTik mirror over VXLAN (UDP 4789)
  sudo ./$SCRIPT_NAME --mode docker --vxlan-remote 10.10.20.1 --vxlan-vni 100 --with-evebox
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -i|--iface)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        CAPTURE_IFACE="$2"
        shift 2
        ;;
      --mode)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        MODE="$2"
        shift 2
        ;;
      --home-net)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        HOME_NET="$2"
        shift 2
        ;;
      --stack-dir)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        STACK_DIR="$2"
        shift 2
        ;;
      --with-evebox)
        WITH_EVEBOX="true"
        shift
        ;;
      --evebox-bind)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        EVEBOX_BIND="$2"
        shift 2
        ;;
      --evebox-port)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        EVEBOX_PORT="$2"
        shift 2
        ;;
      --evebox-days)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        EVEBOX_RETENTION_DAYS="$2"
        shift 2
        ;;
      --with-crowdsec)
        WITH_CROWDSEC="true"
        shift
        ;;
      --ingest-url)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        INGEST_URL="$2"
        shift 2
        ;;
      --ingest-token-file)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        INGEST_TOKEN_FILE="$2"
        shift 2
        ;;
      --vxlan-remote)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        VXLAN_REMOTE="$2"
        shift 2
        ;;
      --vxlan-local)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        VXLAN_LOCAL="$2"
        shift 2
        ;;
      --vxlan-vni)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        VXLAN_VNI="$2"
        shift 2
        ;;
      --vxlan-port)
        [[ $# -ge 2 ]] || die "Missing value for $1"
        VXLAN_PORT="$2"
        shift 2
        ;;
      --no-offload-service)
        DISABLE_OFFLOADS="false"
        shift
        ;;
      --allow-non-x64)
        ALLOW_NON_X64="true"
        shift
        ;;
      --dry-run)
        DRY_RUN="true"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done
}

check_environment() {
  if [[ "$DRY_RUN" != "true" && "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Please run as root (e.g. sudo ./$SCRIPT_NAME ...)"
  fi

  local arch
  arch="$(uname -m)"
  if [[ "$arch" != "x86_64" && "$arch" != "amd64" && "$ALLOW_NON_X64" != "true" ]]; then
    die "Expected x86_64/amd64 VM host, got '$arch'. Pass --allow-non-x64 to override."
  fi

  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_CODENAME="${VERSION_CODENAME:-${UBUNTU_CODENAME:-unknown}}"
    OS_PRETTY="${PRETTY_NAME:-$OS_ID $OS_CODENAME}"
  else
    die "/etc/os-release not found; unsupported OS."
  fi

  case "$MODE" in
    auto|native|docker) ;;
    *) die "Invalid --mode '$MODE'. Expected: auto, native, or docker." ;;
  esac

  if [[ "$WITH_EVEBOX" == "true" || "$WITH_CROWDSEC" == "true" ]]; then
    if [[ "$MODE" == "native" ]]; then
      die "--with-evebox and --with-crowdsec require --mode docker (or --mode auto)."
    fi
    if [[ "$MODE" == "auto" ]]; then
      log "EveBox/CrowdSec requested: selecting --mode docker."
      MODE="docker"
    fi
  fi

  if [[ "$MODE" == "auto" ]]; then
    case "$OS_ID:$OS_CODENAME" in
      ubuntu:*)
        MODE="native"
        ;;
      debian:trixie|debian:sid)
        MODE="native"
        ;;
      debian:bookworm)
        log "Debian 12 (bookworm) backports only ship Suricata 7; switching to --mode docker (Suricata 8.0)."
        MODE="docker"
        ;;
      *)
        log "OS '$OS_ID $OS_CODENAME' has no verified native Suricata 8 repo; switching to --mode docker."
        MODE="docker"
        ;;
    esac
  fi

  if [[ "$MODE" == "native" ]]; then
    if [[ "$OS_ID" == "debian" && "$OS_CODENAME" == "bookworm" ]]; then
      die "Debian 12 (bookworm) bookworm-backports ships Suricata 7, not Suricata 8. Use --mode docker."
    fi
    if [[ "$OS_ID" != "ubuntu" && "$OS_ID" != "debian" ]]; then
      die "Native mode supports Ubuntu and Debian 13 (trixie). Use --mode docker on '$OS_ID'."
    fi
  fi

  if [[ -n "$INGEST_URL" && "$WITH_CROWDSEC" != "true" ]]; then
    warn "--ingest-url only applies when --with-crowdsec is enabled; ignoring."
  fi
  if [[ -n "$INGEST_TOKEN_FILE" && "$DRY_RUN" != "true" && ! -r "$INGEST_TOKEN_FILE" ]]; then
    die "Cannot read --ingest-token-file '$INGEST_TOKEN_FILE'"
  fi
}

resolve_capture_interface() {
  if [[ -n "$VXLAN_REMOTE" ]]; then
    [[ "$VXLAN_VNI" =~ ^[0-9]+$ ]] || die "Invalid --vxlan-vni '$VXLAN_VNI'"
    [[ "$VXLAN_PORT" =~ ^[0-9]+$ ]] || die "Invalid --vxlan-port '$VXLAN_PORT'"
    VXLAN_IFACE="vxlan${VXLAN_VNI}"
    if [[ -z "$CAPTURE_IFACE" ]]; then
      CAPTURE_IFACE="$VXLAN_IFACE"
    fi
    log "VXLAN mirror enabled: remote=$VXLAN_REMOTE vni=$VXLAN_VNI port=$VXLAN_PORT -> iface=$CAPTURE_IFACE"
    return 0
  fi

  if [[ -n "$CAPTURE_IFACE" ]]; then
    if [[ "$DRY_RUN" != "true" ]] && ! ip link show dev "$CAPTURE_IFACE" >/dev/null 2>&1; then
      die "Capture interface '$CAPTURE_IFACE' does not exist. Check 'ip -br link'."
    fi
    return 0
  fi

  local candidates=()
  if [[ -d /sys/class/net ]]; then
    local dev
    for dev in /sys/class/net/*; do
      dev="$(basename -- "$dev")"
      [[ "$dev" == "lo" || "$dev" == docker* || "$dev" == br-* || "$dev" == veth* ]] && continue
      candidates+=("$dev")
    done
  fi

  if [[ "${#candidates[@]}" -eq 1 ]]; then
    CAPTURE_IFACE="${candidates[0]}"
    log "Auto-detected single capture interface: $CAPTURE_IFACE"
  elif [[ "$DRY_RUN" == "true" ]]; then
    CAPTURE_IFACE="eth0"
    warn "Dry-run fallback interface '$CAPTURE_IFACE' (pass -i <iface> in real execution)."
  else
    die "Multiple or zero NICs found (${candidates[*]:-none}). Specify capture interface explicitly with -i <iface>."
  fi
}

detect_memcaps() {
  if [[ -r /proc/meminfo ]]; then
    local mem_kb
    mem_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
    if [[ "$mem_kb" =~ ^[0-9]+$ && "$mem_kb" -gt 0 ]]; then
      HOST_RAM_MB=$(( mem_kb / 1024 ))
    fi
  fi

  if [[ "$HOST_RAM_MB" -lt 3500 ]]; then
    warn "Host RAM is ${HOST_RAM_MB} MiB (< 3.5 GiB). Suricata 8 + ET Open recommends >= 4 GiB RAM."
    FLOW_MEMCAP="128mb"
    STREAM_MEMCAP="128mb"
    REASSEMBLY_MEMCAP="256mb"
  elif [[ "$HOST_RAM_MB" -lt 7500 ]]; then
    FLOW_MEMCAP="256mb"
    STREAM_MEMCAP="256mb"
    REASSEMBLY_MEMCAP="512mb"
  else
    FLOW_MEMCAP="512mb"
    STREAM_MEMCAP="512mb"
    REASSEMBLY_MEMCAP="1gb"
  fi
  log "Sized memcaps for ${HOST_RAM_MB} MiB RAM: flow=$FLOW_MEMCAP stream=$STREAM_MEMCAP reassembly=$REASSEMBLY_MEMCAP"
}

write_file_content() {
  local target_path="$1"
  local mode_oct="$2"
  local content="$3"

  if [[ "$DRY_RUN" == "true" ]]; then
    log "[DRY-RUN] Would write $target_path (mode $mode_oct)"
    return 0
  fi

  mkdir -p -- "$(dirname -- "$target_path")"
  local tmp_file
  tmp_file="$(mktemp "${target_path}.XXXXXX")"
  printf '%s\n' "$content" > "$tmp_file"
  chmod "$mode_oct" "$tmp_file"
  mv -f -- "$tmp_file" "$target_path"
}

setup_vxlan_service() {
  [[ -n "$VXLAN_REMOTE" ]] || return 0
  local local_opt=""
  if [[ -n "$VXLAN_LOCAL" ]]; then
    local_opt=" local $VXLAN_LOCAL"
  fi

  local unit_content
  unit_content="$(cat <<EOF
[Unit]
Description=Create VXLAN mirror interface $VXLAN_IFACE for Suricata
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'ip link show dev $VXLAN_IFACE >/dev/null 2>&1 || ip link add $VXLAN_IFACE type vxlan id $VXLAN_VNI remote $VXLAN_REMOTE${local_opt} dstport $VXLAN_PORT nolearning; ip link set dev $VXLAN_IFACE up promisc on'
ExecStop=/bin/sh -c 'ip link del dev $VXLAN_IFACE 2>/dev/null || true'

[Install]
WantedBy=multi-user.target
EOF
)"
  write_file_content "/etc/systemd/system/suricata-vxlan.service" "0644" "$unit_content"
  run_cmd systemctl daemon-reload
  run_cmd systemctl enable --now suricata-vxlan.service
}

setup_nic_offloads_service() {
  [[ "$DISABLE_OFFLOADS" == "true" ]] || return 0

  # Disable GRO/LRO/TSO/GSO/VLAN offload so NIC does not pass coalesced >1500B
  # super-packets to AF_PACKET (which breaks TCP stream reassembly & dsize rules).
  local tune_script
  tune_script="$(cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
iface="${1:?Missing interface name}"
ip link set dev "$iface" up promisc on
if command -v ethtool >/dev/null 2>&1; then
  for feat in gro lro tso gso rxvlan txvlan; do
    ethtool -K "$iface" "$feat" off >/dev/null 2>&1 || true
  done
fi
EOF
)"
  write_file_content "/usr/local/sbin/suricata-nic-tune.sh" "0755" "$tune_script"

  local unit_content
  unit_content="$(cat <<'EOF'
[Unit]
Description=Tune capture interface %i for Suricata AF_PACKET (promisc, offloads off)
After=network-online.target suricata-vxlan.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/suricata-nic-tune.sh %i

[Install]
WantedBy=multi-user.target
EOF
)"
  write_file_content "/etc/systemd/system/suricata-nic-tune@.service" "0644" "$unit_content"
  run_cmd systemctl daemon-reload
  run_cmd systemctl enable --now "suricata-nic-tune@${CAPTURE_IFACE}.service"
}

write_mikrotik_sensor_yaml() {
  local dest_yaml="$1"
  local sensor_cfg
  # Only override top-level sections we deliberately replace (never replace
  # top-level app-layer here, or other protocols like http/dns/smb get wiped).
  sensor_cfg="$(cat <<EOF
%YAML 1.1
---
vars:
  address-groups:
    HOME_NET: "$HOME_NET"
    EXTERNAL_NET: "!\$HOME_NET"

default-rule-path: /var/lib/suricata/rules
rule-files:
  - suricata.rules

af-packet:
  - interface: $CAPTURE_IFACE
    threads: auto
    cluster-id: 99
    cluster-type: cluster_flow
    defrag: yes
    use-mmap: yes
    tpacket-v3: yes

flow:
  memcap: $FLOW_MEMCAP
  hash-size: 65536
  prealloc: 10000

stream:
  memcap: $STREAM_MEMCAP
  checksum-validation: no
  reassembly:
    memcap: $REASSEMBLY_MEMCAP
    depth: 1mb

outputs:
  - fast:
      enabled: yes
      filename: fast.log
      append: yes
  - eve-log:
      enabled: yes
      filetype: regular
      filename: eve.json
      pcap-file: false
      community-id: true
      types:
        - alert:
            payload: yes
            payload-buffer-size: 4kb
            payload-printable: yes
            packet: yes
            metadata: yes
            tagged-packets: yes
        - anomaly:
            enabled: yes
            types:
              decode: yes
              stream: yes
              applayer: yes
        - http:
            extended: yes
        - dns:
            version: 2
        - tls:
            extended: yes
            custom: [subject, issuer, sni, version, ja3, ja3s, ja4, client_alpns]
        - quic
        - ssh
        - flow
        - stats:
            totals: yes
            threads: no
            deltas: yes
  - stats:
      enabled: yes
      filename: stats.log
      append: yes
      totals: yes
      threads: no
EOF
)"
  write_file_content "$dest_yaml" "0644" "$sensor_cfg"
}

ensure_yaml_include() {
  local main_yaml="$1"
  local include_path="$2"
  local backup_yaml="${main_yaml}.orig.bak"

  if [[ "$DRY_RUN" == "true" ]]; then
    log "[DRY-RUN] Would back up $main_yaml -> $backup_yaml and ensure 'include: $include_path'"
    return 0
  fi

  [[ -f "$main_yaml" ]] || die "Suricata config not found: $main_yaml"
  if [[ ! -f "$backup_yaml" ]]; then
    cp -a -- "$main_yaml" "$backup_yaml"
  fi
  if ! grep -qF "include: $include_path" "$main_yaml"; then
    printf '\n# Managed by %s\ninclude: %s\n' "$SCRIPT_NAME" "$include_path" >> "$main_yaml"
  fi
}

verify_suricata_version_8() {
  local ver_line="$1"
  if [[ ! "$ver_line" =~ ([0-9]+)\.([0-9]+) ]]; then
    die "Could not parse Suricata version from: '$ver_line'"
  fi
  local major="${BASH_REMATCH[1]}"
  if [[ "$major" -lt 8 ]]; then
    die "Installed Suricata is major version $major ('$ver_line'), expected >= 8."
  fi
  log "Verified Suricata version: $ver_line"
}

install_native() {
  log "Installing Suricata 8 natively on $OS_PRETTY..."
  export DEBIAN_FRONTEND=noninteractive

  run_cmd apt-get update
  run_cmd apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg ethtool jq logrotate iproute2 python3-yaml

  if [[ "$OS_ID" == "ubuntu" ]]; then
    run_cmd apt-get install -y --no-install-recommends software-properties-common
    if ! grep -Rqs "oisf/suricata-stable" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
      run_cmd add-apt-repository -y ppa:oisf/suricata-stable
    fi
    run_cmd apt-get update
    run_cmd apt-get install -y suricata suricata-update
  elif [[ "$OS_ID" == "debian" && ( "$OS_CODENAME" == "trixie" || "$OS_CODENAME" == "sid" ) ]]; then
    if [[ "$OS_CODENAME" == "trixie" ]] && ! grep -Rqs "trixie-backports" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
      write_file_content "/etc/apt/sources.list.d/trixie-backports.list" "0644" \
        "deb http://deb.debian.org/debian trixie-backports main"
      run_cmd apt-get update
      run_cmd apt-get install -y -t trixie-backports suricata suricata-update
    else
      run_cmd apt-get install -y suricata suricata-update
    fi
  fi

  if [[ "$DRY_RUN" != "true" ]]; then
    verify_suricata_version_8 "$(suricata -V)"
  fi

  setup_vxlan_service
  setup_nic_offloads_service

  local sensor_yaml="/etc/suricata/mikrotik-sensor.yaml"
  write_mikrotik_sensor_yaml "$sensor_yaml"
  ensure_yaml_include "/etc/suricata/suricata.yaml" "$sensor_yaml"

  # Set JA3/JA4 on CLI so we never overwrite app-layer.protocols.* defaults
  local default_file
  default_file="$(cat <<EOF
# Managed by $SCRIPT_NAME
RUN=yes
LISTENMODE=af-packet
IFACE=$CAPTURE_IFACE
SURCONF=/etc/suricata/suricata.yaml
OPTIONS="-i $CAPTURE_IFACE --set app-layer.protocols.tls.ja4-fingerprints=yes --set app-layer.protocols.tls.ja3-fingerprints=yes"
SURICATA_OPTIONS="-i $CAPTURE_IFACE --set app-layer.protocols.tls.ja4-fingerprints=yes --set app-layer.protocols.tls.ja3-fingerprints=yes"
EOF
)"
  write_file_content "/etc/default/suricata" "0644" "$default_file"

  log "Updating Emerging Threats Open rules via suricata-update..."
  run_cmd suricata-update

  log "Validating Suricata configuration (suricata -T)..."
  run_cmd suricata -T -c /etc/suricata/suricata.yaml \
    --set app-layer.protocols.tls.ja4-fingerprints=yes \
    --set app-layer.protocols.tls.ja3-fingerprints=yes

  if [[ "$DRY_RUN" != "true" ]] && id suricata >/dev/null 2>&1; then
    chown -R suricata:suricata /var/log/suricata /var/lib/suricata
  fi

  # Daily rules update timer (reloads rules live via SIGUSR2 / systemctl reload)
  local upd_svc
  upd_svc="$(cat <<'EOF'
[Unit]
Description=Daily Suricata rule update (suricata-update)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/suricata-update
ExecStartPost=/bin/systemctl reload suricata.service
EOF
)"
  local upd_timer
  upd_timer="$(cat <<'EOF'
[Unit]
Description=Run suricata-update daily

[Timer]
OnCalendar=*-*-* 03:15:00
RandomizedDelaySec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF
)"
  write_file_content "/etc/systemd/system/suricata-update.service" "0644" "$upd_svc"
  write_file_content "/etc/systemd/system/suricata-update.timer" "0644" "$upd_timer"

  # Ensure SIGHUP logrotate rule exists (reopens eve.json cleanly without data loss)
  if [[ ! -f /etc/logrotate.d/suricata ]]; then
    local lr_cfg
    lr_cfg="$(cat <<'EOF'
/var/log/suricata/*.log /var/log/suricata/*.json {
    daily
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
    sharedscripts
    postrotate
        systemctl kill -s HUP suricata.service >/dev/null 2>&1 || true
    endscript
}
EOF
)"
    write_file_content "/etc/logrotate.d/suricata" "0644" "$lr_cfg"
  fi

  run_cmd systemctl daemon-reload
  run_cmd systemctl enable --now suricata-update.timer
  run_cmd systemctl enable suricata.service
  run_cmd systemctl restart suricata.service
}

ensure_docker() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    log "Docker & Docker Compose plugin already installed."
    return 0
  fi

  log "Installing Docker Engine & Compose plugin for $OS_ID ($OS_CODENAME)..."
  export DEBIAN_FRONTEND=noninteractive
  run_cmd apt-get update
  run_cmd apt-get install -y --no-install-recommends ca-certificates curl gnupg ethtool jq logrotate iproute2

  if [[ "$DRY_RUN" != "true" ]]; then
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${OS_ID}/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    local arch_dpkg
    arch_dpkg="$(dpkg --print-architecture)"
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/%s %s stable\n' \
      "$arch_dpkg" "$OS_ID" "$OS_CODENAME" > /etc/apt/sources.list.d/docker.list
    apt-get update
    apt-get install -y --no-install-recommends docker-ce docker-ce-cli containerd.io docker-compose-plugin
    systemctl enable --now docker
  else
    log "[DRY-RUN] Would add Docker official apt repository and install docker-ce + docker-compose-plugin"
  fi
}

install_docker_stack() {
  ensure_docker
  setup_vxlan_service
  setup_nic_offloads_service

  local etc_dir="$STACK_DIR/etc-suricata"
  local lib_dir="$STACK_DIR/lib-suricata"
  local log_dir="$STACK_DIR/logs"
  local evebox_dir="$STACK_DIR/evebox-data"
  local cs_db_dir="$STACK_DIR/crowdsec-db"
  local cs_cfg_dir="$STACK_DIR/crowdsec-config"

  run_cmd mkdir -p "$etc_dir" "$lib_dir" "$log_dir"
  [[ "$WITH_EVEBOX" == "true" ]] && run_cmd mkdir -p "$evebox_dir"
  [[ "$WITH_CROWDSEC" == "true" ]] && run_cmd mkdir -p "$cs_db_dir" "$cs_cfg_dir/acquis.d" "$cs_cfg_dir/notifications"

  log "Pulling Suricata image $SURICATA_IMAGE..."
  run_cmd docker pull "$SURICATA_IMAGE"

  if [[ "$DRY_RUN" != "true" ]]; then
    verify_suricata_version_8 "$(docker run --rm "$SURICATA_IMAGE" -V)"
    local sur_uid sur_gid
    sur_uid="$(docker run --rm --entrypoint id "$SURICATA_IMAGE" -u suricata 2>/dev/null || echo 1000)"
    sur_gid="$(docker run --rm --entrypoint id "$SURICATA_IMAGE" -g suricata 2>/dev/null || echo 1000)"
    chown -R "${sur_uid}:${sur_gid}" "$etc_dir" "$lib_dir" "$log_dir"

    # Seed default /etc/suricata templates from image if directory is empty
    if [[ ! -f "$etc_dir/suricata.yaml" ]]; then
      log "Seeding default /etc/suricata configuration from $SURICATA_IMAGE..."
      docker run --rm -v "$etc_dir:/mnt/etc" --entrypoint /bin/sh "$SURICATA_IMAGE" \
        -c 'cp -a /etc/suricata/. /mnt/etc/'
      chown -R "${sur_uid}:${sur_gid}" "$etc_dir"
    fi
  fi

  local sensor_yaml="$etc_dir/mikrotik-sensor.yaml"
  write_mikrotik_sensor_yaml "$sensor_yaml"
  ensure_yaml_include "$etc_dir/suricata.yaml" "/etc/suricata/mikrotik-sensor.yaml"

  if [[ "$WITH_EVEBOX" == "true" ]]; then
    local evebox_cfg
    evebox_cfg="$(cat <<EOF
data-directory: /var/lib/evebox
database:
  type: sqlite
  retention:
    days: $EVEBOX_RETENTION_DAYS
input:
  enabled: true
  paths:
    - "/var/log/suricata/eve.json"
EOF
)"
    write_file_content "$STACK_DIR/evebox.yaml" "0644" "$evebox_cfg"
  fi

  if [[ "$WITH_CROWDSEC" == "true" ]]; then
    log "Pulling CrowdSec image $CROWDSEC_IMAGE..."
    run_cmd docker pull "$CROWDSEC_IMAGE"
    if [[ "$DRY_RUN" != "true" && ! -f "$cs_cfg_dir/config.yaml" ]]; then
      log "Seeding baseline /etc/crowdsec files (config.yaml, profiles.yaml) from $CROWDSEC_IMAGE..."
      docker run --rm -v "$cs_cfg_dir:/mnt/cs" --entrypoint /bin/sh "$CROWDSEC_IMAGE" \
        -c 'cp -an /etc/crowdsec/. /mnt/cs/'
    fi

    local acquis_cfg
    acquis_cfg="$(cat <<'EOF'
filenames:
  - /var/log/suricata/eve.json
labels:
  type: suricata
EOF
)"
    write_file_content "$cs_cfg_dir/acquis.d/suricata.yaml" "0644" "$acquis_cfg"

    if [[ -n "$INGEST_URL" ]]; then
      local headers_block="  Content-Type: application/json"
      if [[ -n "$INGEST_TOKEN_FILE" && "$DRY_RUN" != "true" ]]; then
        local token_val
        token_val="$(tr -d '\r\n' < "$INGEST_TOKEN_FILE")"
        headers_block+=$'\n'"  Authorization: \"Bearer ${token_val}\""
      elif [[ -n "$INGEST_TOKEN_FILE" ]]; then
        headers_block+=$'\n'"  Authorization: \"Bearer <FROM_TOKEN_FILE>\""
      fi

      local http_notif
      http_notif="$(cat <<EOF
type: http
name: mikrotik_mcp_ingest
log_level: info
format: |
  {
    "version": 1,
    "source": "crowdsec-lapi",
    "alerts": {{ . | toJson }}
  }
url: $INGEST_URL
method: POST
headers:
${headers_block}
timeout: 10s
EOF
)"
      write_file_content "$cs_cfg_dir/notifications/http.yaml" "0600" "$http_notif"

      if [[ "$DRY_RUN" != "true" && -f "$cs_cfg_dir/profiles.yaml" ]] && ! grep -qF "mikrotik_mcp_ingest" "$cs_cfg_dir/profiles.yaml"; then
        log "Prepending mikrotik_mcp_ingest notification to CrowdSec profiles.yaml..."
        local prof_tmp
        prof_tmp="$(mktemp "${cs_cfg_dir}/profiles.yaml.XXXXXX")"
        {
          cat <<'EOF'
name: mikrotik_mcp_alert_forward
filters:
  - Alert.Remediation == true && Alert.GetScope() == "Ip"
notifications:
  - mikrotik_mcp_ingest
on_success: continue
---
EOF
          cat "$cs_cfg_dir/profiles.yaml"
        } > "$prof_tmp"
        chmod 0644 "$prof_tmp"
        mv -f -- "$prof_tmp" "$cs_cfg_dir/profiles.yaml"
      fi
    fi
  fi

  local compose_content
  compose_content="$(cat <<EOF
services:
  suricata:
    image: $SURICATA_IMAGE
    container_name: suricata
    restart: unless-stopped
    network_mode: host
    cap_add:
      - NET_ADMIN
      - NET_RAW
      - SYS_NICE
    environment:
      SURICATA_OPTIONS: "-i ${CAPTURE_IFACE} --set app-layer.protocols.tls.ja4-fingerprints=yes --set app-layer.protocols.tls.ja3-fingerprints=yes"
    volumes:
      - ./etc-suricata:/etc/suricata
      - ./lib-suricata:/var/lib/suricata
      - ./logs:/var/log/suricata
EOF
)"

  if [[ "$WITH_EVEBOX" == "true" ]]; then
    compose_content+=$'\n'"$(cat <<EOF

  evebox:
    image: $EVEBOX_IMAGE
    container_name: evebox
    restart: unless-stopped
    depends_on:
      - suricata
    ports:
      - "${EVEBOX_BIND}:${EVEBOX_PORT}:5636"
    volumes:
      - ./logs:/var/log/suricata:ro
      - ./evebox-data:/var/lib/evebox
      - ./evebox.yaml:/etc/evebox/evebox.yaml:ro
    command:
      - server
      - -c
      - /etc/evebox/evebox.yaml
      - --host
      - "0.0.0.0"
      - --port
      - "5636"
EOF
)"
  fi

  if [[ "$WITH_CROWDSEC" == "true" ]]; then
    compose_content+=$'\n'"$(cat <<EOF

  crowdsec:
    image: $CROWDSEC_IMAGE
    container_name: crowdsec
    restart: unless-stopped
    depends_on:
      - suricata
    environment:
      COLLECTIONS: "crowdsecurity/suricata crowdsecurity/whitelist-good-actors"
    volumes:
      - ./logs:/var/log/suricata:ro
      - ./crowdsec-db:/var/lib/crowdsec/data
      - ./crowdsec-config:/etc/crowdsec
EOF
)"
  fi

  write_file_content "$STACK_DIR/docker-compose.yml" "0644" "$compose_content"

  log "Fetching initial ruleset (suricata-update) inside container..."
  if [[ "$DRY_RUN" != "true" ]]; then
    docker run --rm --user suricata \
      -v "$etc_dir:/etc/suricata" \
      -v "$lib_dir:/var/lib/suricata" \
      -v "$log_dir:/var/log/suricata" \
      --entrypoint suricata-update \
      "$SURICATA_IMAGE" -f
  else
    log "[DRY-RUN] Would run suricata-update -f inside $SURICATA_IMAGE"
  fi

  log "Validating Suricata configuration (suricata -T)..."
  if [[ "$DRY_RUN" != "true" ]]; then
    docker run --rm --user "${sur_uid}:${sur_gid}" \
      -v "$etc_dir:/etc/suricata:ro" \
      -v "$lib_dir:/var/lib/suricata:ro" \
      -v "$log_dir:/var/log/suricata" \
      "$SURICATA_IMAGE" \
      -T -c /etc/suricata/suricata.yaml \
      --set app-layer.protocols.tls.ja4-fingerprints=yes \
      --set app-layer.protocols.tls.ja3-fingerprints=yes
    chown -R "${sur_uid}:${sur_gid}" "$lib_dir" "$log_dir"
  else
    log "[DRY-RUN] Would validate configuration with suricata -T"
  fi

  log "Starting Docker Compose stack in $STACK_DIR..."
  run_cmd docker compose -f "$STACK_DIR/docker-compose.yml" up -d

  # Daily rule refresh + live reload via suricatasc or SIGUSR2
  local docker_upd_svc
  docker_upd_svc="$(cat <<EOF
[Unit]
Description=Daily Suricata Docker rule update (suricata-update)
After=docker.service network-online.target
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/usr/bin/docker exec --user suricata suricata suricata-update -f
ExecStartPost=/bin/sh -c 'docker exec --user suricata suricata suricatasc -c reload-rules >/dev/null 2>&1 || docker kill -s USR2 suricata'
EOF
)"
  local docker_upd_timer
  docker_upd_timer="$(cat <<'EOF'
[Unit]
Description=Run Suricata Docker rule update daily

[Timer]
OnCalendar=*-*-* 03:15:00
RandomizedDelaySec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF
)"
  write_file_content "/etc/systemd/system/suricata-docker-update.service" "0644" "$docker_upd_svc"
  write_file_content "/etc/systemd/system/suricata-docker-update.timer" "0644" "$docker_upd_timer"

  # Logrotate sending SIGHUP to container so eve.json rotates cleanly
  local docker_lr
  docker_lr="$(cat <<EOF
$log_dir/*.log $log_dir/*.json {
    daily
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
    sharedscripts
    postrotate
        docker kill -s HUP suricata >/dev/null 2>&1 || true
    endscript
}
EOF
)"
  write_file_content "/etc/logrotate.d/suricata-docker" "0644" "$docker_lr"

  run_cmd systemctl daemon-reload
  run_cmd systemctl enable --now suricata-docker-update.timer
}

print_summary() {
  cat <<EOF

==============================================================================
Suricata 8 Installation Complete ($MODE mode)
==============================================================================
OS:                 $OS_PRETTY
Capture interface:  $CAPTURE_IFACE
HOME_NET:           $HOME_NET
Memcaps:            flow=$FLOW_MEMCAP, stream=$STREAM_MEMCAP, reassembly=$REASSEMBLY_MEMCAP
NIC offload tune:   $DISABLE_OFFLOADS (suricata-nic-tune@${CAPTURE_IFACE}.service)
EOF

  if [[ "$MODE" == "native" ]]; then
    cat <<EOF
Config:             /etc/suricata/suricata.yaml (+ /etc/suricata/mikrotik-sensor.yaml)
Logs:               /var/log/suricata/eve.json
Rules:              /var/lib/suricata/rules/suricata.rules
Service check:      systemctl status suricata suricata-update.timer
EOF
  else
    cat <<EOF
Compose stack:      $STACK_DIR/docker-compose.yml
Config:             $STACK_DIR/etc-suricata/mikrotik-sensor.yaml
Logs:               $STACK_DIR/logs/eve.json
EveBox enabled:     $WITH_EVEBOX (https://${EVEBOX_BIND}:${EVEBOX_PORT})
CrowdSec enabled:   $WITH_CROWDSEC
Stack check:        docker compose -f $STACK_DIR/docker-compose.yml ps
EOF
    if [[ "$WITH_EVEBOX" == "true" ]]; then
      cat <<EOF
EveBox password:    docker logs evebox | grep -i password
EOF
    fi
  fi

  cat <<EOF

Next steps on MikroTik RouterOS 7:
  1. Prefer hardware Switch Port Mirroring (/interface/ethernet/switch) or
     vSwitch port mirror (do NOT disable FastTrack/L3HW; mirror LAN before NAT).
  2. For remote L3 mirroring without SPAN:
     /interface/vxlan/add name=vxlan-suricata vni=${VXLAN_VNI} remote-ip=<VM_IP> port=${VXLAN_PORT}
  3. Verify offloads on VM: ethtool -k $CAPTURE_IFACE | grep -E 'generic-receive|large-receive'
  4. Test alert flow from behind mirrored segment: curl -fsSL http://testmyids.com
==============================================================================
EOF
}

main() {
  parse_args "$@"
  check_environment
  detect_memcaps
  resolve_capture_interface

  if [[ "$MODE" == "native" ]]; then
    install_native
  else
    install_docker_stack
  fi

  print_summary
}

main "$@"
