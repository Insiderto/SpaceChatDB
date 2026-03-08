#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0 --public-ip 203.0.113.10 --email admin@example.com" >&2
  exit 1
fi

if [[ ! -f "package.json" || ! -f "spacetimedb/Cargo.toml" ]]; then
  echo "Run this script from the repository root." >&2
  exit 1
fi

SERVICE_NAME="spacechatdb"
IMAGE_NAME="localhost/spacechatdb:latest"
DB_NAME="spacechat"
DOMAIN=""
PUBLIC_IP=""
ACME_EMAIL=""
SITE_ADDRESS=""
PUBLIC_URI=""
PUBLISH_MODE="if-changed"
DELETE_DATA_ON_PUBLISH="0"

usage() {
  cat <<'EOF'
Usage:
  sudo ./deploy/podman/install-vps.sh --domain chat.example.com [options]
  sudo ./deploy/podman/install-vps.sh --public-ip 203.0.113.10 --email admin@example.com [options]

Options:
  --domain <fqdn>         Public domain for HTTPS. Required for browser mic/camera support.
  --public-ip <ipv4>      Public IPv4 for IP-only HTTPS using Let's Encrypt IP certificates.
  --email <email>         ACME email for Caddy / Let's Encrypt.
  --db-name <name>        SpacetimeDB database name. Default: spacechat
  --service-name <name>   systemd service name. Default: spacechatdb
  --image-name <name>     Local Podman image tag. Default: localhost/spacechatdb:latest
  --site-address <addr>   Caddy site address override. Default: public IP, domain, or :80
  --public-uri <uri>      Public SpacetimeDB URI override for runtime config.
  --publish-mode <mode>   one of: if-changed, always, never. Default: if-changed
  --delete-data           Republish with --delete-data
  --help                  Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain)
      DOMAIN="${2:-}"
      shift 2
      ;;
    --public-ip)
      PUBLIC_IP="${2:-}"
      shift 2
      ;;
    --email)
      ACME_EMAIL="${2:-}"
      shift 2
      ;;
    --db-name)
      DB_NAME="${2:-}"
      shift 2
      ;;
    --service-name)
      SERVICE_NAME="${2:-}"
      shift 2
      ;;
    --image-name)
      IMAGE_NAME="${2:-}"
      shift 2
      ;;
    --site-address)
      SITE_ADDRESS="${2:-}"
      shift 2
      ;;
    --public-uri)
      PUBLIC_URI="${2:-}"
      shift 2
      ;;
    --publish-mode)
      PUBLISH_MODE="${2:-}"
      shift 2
      ;;
    --delete-data)
      DELETE_DATA_ON_PUBLISH="1"
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ -n "${DOMAIN}" && -n "${PUBLIC_IP}" ]]; then
  echo "Use either --domain or --public-ip, not both." >&2
  exit 1
fi

if [[ -z "${DOMAIN}" && -z "${PUBLIC_IP}" && -z "${SITE_ADDRESS}" ]]; then
  echo "Pass --domain or --public-ip. Public HTTPS is required for browser mic/camera access." >&2
  exit 1
fi

if [[ -n "${PUBLIC_IP}" && -z "${ACME_EMAIL}" ]]; then
  echo "--email is required with --public-ip so Let's Encrypt account and expiry notices have a real contact." >&2
  exit 1
fi

if [[ -z "${SITE_ADDRESS}" && -n "${PUBLIC_IP}" ]]; then
  SITE_ADDRESS="${PUBLIC_IP}"
fi

if [[ -z "${SITE_ADDRESS}" && -n "${DOMAIN}" ]]; then
  SITE_ADDRESS="${DOMAIN}"
fi

ENV_DIR="/etc/${SERVICE_NAME}"
ENV_FILE="${ENV_DIR}/container.env"
UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
STDB_VOLUME="${SERVICE_NAME}-stdb"
LEGO_VOLUME="${SERVICE_NAME}-lego"
CADDY_DATA_VOLUME="${SERVICE_NAME}-caddy-data"
CADDY_CONFIG_VOLUME="${SERVICE_NAME}-caddy-config"

apt-get update
apt-get install -y podman

mkdir -p "${ENV_DIR}"

cat >"${ENV_FILE}" <<EOF
SPACECHAT_DB_NAME=${DB_NAME}
SPACECHAT_DOMAIN=${DOMAIN}
SPACECHAT_PUBLIC_IP=${PUBLIC_IP}
SPACECHAT_SITE_ADDRESS=${SITE_ADDRESS}
SPACECHAT_ACME_EMAIL=${ACME_EMAIL}
SPACECHAT_STDB_PUBLIC_URI=${PUBLIC_URI}
SPACECHAT_PUBLISH_MODE=${PUBLISH_MODE}
SPACECHAT_DELETE_DATA_ON_PUBLISH=${DELETE_DATA_ON_PUBLISH}
EOF

podman volume create "${STDB_VOLUME}" >/dev/null
podman volume create "${LEGO_VOLUME}" >/dev/null
podman volume create "${CADDY_DATA_VOLUME}" >/dev/null
podman volume create "${CADDY_CONFIG_VOLUME}" >/dev/null

podman build -t "${IMAGE_NAME}" -f deploy/podman/Containerfile .

cat >"${UNIT_FILE}" <<EOF
[Unit]
Description=SpaceChatDB container
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
Restart=always
RestartSec=5
TimeoutStopSec=30
EnvironmentFile=${ENV_FILE}
ExecStartPre=-/usr/bin/podman rm -f ${SERVICE_NAME}
ExecStart=/usr/bin/podman run --name ${SERVICE_NAME} --replace --rm --env-file ${ENV_FILE} -p 80:80 -p 443:443 -v ${STDB_VOLUME}:/var/lib/spacetimedb -v ${LEGO_VOLUME}:/var/lib/lego -v ${CADDY_DATA_VOLUME}:/data -v ${CADDY_CONFIG_VOLUME}:/config ${IMAGE_NAME}
ExecStop=/usr/bin/podman stop -t 20 ${SERVICE_NAME}
ExecStopPost=-/usr/bin/podman rm -f ${SERVICE_NAME}

[Install]
WantedBy=multi-user.target
EOF

if command -v ufw >/dev/null 2>&1; then
  if ufw status | grep -qv "Status: inactive"; then
    ufw allow 80/tcp >/dev/null || true
    ufw allow 443/tcp >/dev/null || true
  fi
fi

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}"

echo
echo "Deployment complete."
echo "Service: ${SERVICE_NAME}"
echo "Image:   ${IMAGE_NAME}"
echo "DB:      ${DB_NAME}"
if [[ -n "${DOMAIN}" ]]; then
  echo "URL:     https://${DOMAIN}"
fi
if [[ -n "${PUBLIC_IP}" ]]; then
  echo "URL:     https://${PUBLIC_IP}"
fi
echo
echo "Useful commands:"
echo "  systemctl status ${SERVICE_NAME}"
echo "  journalctl -u ${SERVICE_NAME} -f"
echo "  podman logs -f ${SERVICE_NAME}"
