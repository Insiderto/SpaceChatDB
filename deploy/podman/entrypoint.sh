#!/usr/bin/env bash
set -euo pipefail

DB_NAME="${SPACECHAT_DB_NAME:-spacechat}"
STDB_ROOT="${SPACECHAT_STDB_ROOT:-/var/lib/spacetimedb}"
SITE_ROOT="${SPACECHAT_SITE_ROOT:-/srv/spacechat}"
PUBLIC_IP="${SPACECHAT_PUBLIC_IP:-}"
DOMAIN="${SPACECHAT_DOMAIN:-}"
SITE_HOST="${PUBLIC_IP:-${DOMAIN}}"
SITE_ADDRESS="${SPACECHAT_SITE_ADDRESS:-${SITE_HOST:-:80}}"
PUBLISH_MODE="${SPACECHAT_PUBLISH_MODE:-if-changed}"
DELETE_DATA_ON_PUBLISH="${SPACECHAT_DELETE_DATA_ON_PUBLISH:-0}"
MODULE_WASM="/opt/spacechat/module/my_spacetime_app.wasm"
STATE_DIR="${STDB_ROOT}/spacechat-state"
HASH_FILE="${STATE_DIR}/${DB_NAME}.sha256"
CADDYFILE="/etc/caddy/Caddyfile"
RUNTIME_CONFIG_FILE="${SITE_ROOT}/runtime-config.js"
STDB_SERVER_URL="http://127.0.0.1:3000"
SPACETIME_BIN="${SPACETIME_BIN:-/opt/spacetimedb/spacetime}"
LEGO_BIN="${LEGO_BIN:-/usr/local/bin/lego}"
LEGO_PATH="${SPACECHAT_LEGO_PATH:-/var/lib/lego}"
LEGO_CERT_RENEW_INTERVAL="${SPACECHAT_CERT_RENEW_INTERVAL:-12h}"
ACME_EMAIL="${SPACECHAT_ACME_EMAIL:-}"
ACME_SERVER="${SPACECHAT_ACME_SERVER:-https://acme-v02.api.letsencrypt.org/directory}"
CERT_PROFILE="${SPACECHAT_CERT_PROFILE:-shortlived}"
CERT_NAME="${PUBLIC_IP:-${DOMAIN}}"
CERT_FILE="${LEGO_PATH}/certificates/${CERT_NAME}.crt"
KEY_FILE="${LEGO_PATH}/certificates/${CERT_NAME}.key"
CHALLENGE_DIR="${SITE_ROOT}/.well-known/acme-challenge"

mkdir -p "${STDB_ROOT}" "${STATE_DIR}" "${SITE_ROOT}" "${LEGO_PATH}" "${CHALLENGE_DIR}" /data /config /etc/caddy

log() {
  printf '[spacechat] %s\n' "$*"
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log "Missing required command: $1"
    exit 1
  fi
}

json_escape() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "${value}"
}

runtime_public_uri() {
  if [[ -n "${SPACECHAT_STDB_PUBLIC_URI:-}" ]]; then
    printf '%s' "${SPACECHAT_STDB_PUBLIC_URI}"
    return
  fi

  if [[ -n "${PUBLIC_IP}" ]]; then
    printf 'https://%s' "${PUBLIC_IP}"
    return
  fi

  if [[ -n "${SPACECHAT_DOMAIN:-}" ]]; then
    printf 'https://%s' "${SPACECHAT_DOMAIN}"
    return
  fi

  if [[ "${SITE_ADDRESS}" == :* ]]; then
    printf 'http://127.0.0.1%s' "${SITE_ADDRESS}"
    return
  fi

  if [[ "${SITE_ADDRESS}" == *://* ]]; then
    printf '%s' "${SITE_ADDRESS}"
    return
  fi

  printf 'https://%s' "${SITE_ADDRESS}"
}

write_runtime_config() {
  local uri
  uri="$(runtime_public_uri)"

  cat >"${RUNTIME_CONFIG_FILE}" <<EOF
window.__SPACECHAT_CONFIG__ = {
  spacetimedbUri: "$(json_escape "${uri}")",
  spacetimedbDb: "$(json_escape "${DB_NAME}")"
};
EOF
}

write_caddyfile_domain() {
  local global_block=""
  if [[ -n "${SPACECHAT_ACME_EMAIL:-}" ]]; then
    global_block=$'{\n\temail '"${SPACECHAT_ACME_EMAIL}"$'\n}\n\n'
  fi

  cat >"${CADDYFILE}" <<EOF
${global_block}${SITE_ADDRESS} {
  encode gzip zstd

  @health path /healthz
  handle @health {
    respond "ok" 200
  }

  @identity path /v1/identity /v1/identity/*
  handle @identity {
    reverse_proxy ${STDB_SERVER_URL}
  }

  @subscribe path_regexp subscribe ^/v1/database/[^/]+/subscribe$
  handle @subscribe {
    reverse_proxy ${STDB_SERVER_URL}
  }

  @forbidden_api path /v1/*
  handle @forbidden_api {
    respond "blocked" 403
  }

  root * ${SITE_ROOT}
  try_files {path} /index.html
  file_server
}
EOF
}

write_caddyfile_ip() {
  cat >"${CADDYFILE}" <<EOF
{
  auto_https off
}

http://${PUBLIC_IP} {
  root * ${SITE_ROOT}

  @acme_challenge path /.well-known/acme-challenge/*
  handle @acme_challenge {
    file_server
  }

  redir https://{host}{uri} 308
}

https://${PUBLIC_IP} {
  tls ${CERT_FILE} ${KEY_FILE}
  encode gzip zstd

  @health path /healthz
  handle @health {
    respond "ok" 200
  }

  @identity path /v1/identity /v1/identity/*
  handle @identity {
    reverse_proxy ${STDB_SERVER_URL}
  }

  @subscribe path_regexp subscribe ^/v1/database/[^/]+/subscribe$
  handle @subscribe {
    reverse_proxy ${STDB_SERVER_URL}
  }

  @forbidden_api path /v1/*
  handle @forbidden_api {
    respond "blocked" 403
  }

  root * ${SITE_ROOT}
  try_files {path} /index.html
  file_server
}
EOF
}

write_caddyfile() {
  if [[ -n "${PUBLIC_IP}" ]]; then
    write_caddyfile_ip
    return
  fi

  write_caddyfile_domain
}

lego_base_args() {
  local args=(
    --accept-tos
    --path "${LEGO_PATH}"
    --server "${ACME_SERVER}"
    --domains "${PUBLIC_IP}"
  )

  if [[ -n "${ACME_EMAIL}" ]]; then
    args+=(--email "${ACME_EMAIL}")
  fi

  printf '%s\n' "${args[@]}"
}

issue_initial_ip_cert() {
  if [[ -f "${CERT_FILE}" && -f "${KEY_FILE}" ]]; then
    log "Reusing existing IP certificate for ${PUBLIC_IP}"
    return
  fi

  if [[ -z "${PUBLIC_IP}" ]]; then
    return
  fi

  log "Issuing initial IP certificate for ${PUBLIC_IP}"
  mapfile -t args < <(lego_base_args)
  "${LEGO_BIN}" "${args[@]}" --http --profile "${CERT_PROFILE}" run
}

renew_ip_cert() {
  mapfile -t args < <(lego_base_args)
  "${LEGO_BIN}" "${args[@]}" --http --http.webroot "${SITE_ROOT}" --profile "${CERT_PROFILE}" renew --dynamic
}

renew_loop() {
  if [[ -z "${PUBLIC_IP}" ]]; then
    return
  fi

  while true; do
    sleep "${LEGO_CERT_RENEW_INTERVAL}"

    log "Checking IP certificate renewal for ${PUBLIC_IP}"
    if renew_ip_cert; then
      caddy reload --config "${CADDYFILE}" --adapter caddyfile >/dev/null
      log "Caddy reloaded after certificate renewal check"
    else
      log "IP certificate renewal check failed"
    fi
  done
}

wait_for_spacetimedb() {
  local attempts=60

  for ((i = 1; i <= attempts; i++)); do
    if bash -c ':</dev/tcp/127.0.0.1/3000' >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done

  log "SpacetimeDB did not start listening on 127.0.0.1:3000"
  return 1
}

publish_needed() {
  case "${PUBLISH_MODE}" in
    never)
      return 1
      ;;
    always)
      return 0
      ;;
    if-changed|if_changed|if-missing|if_missing)
      local current_hash previous_hash=""
      current_hash="$(sha256sum "${MODULE_WASM}" | awk '{print $1}')"
      if [[ -f "${HASH_FILE}" ]]; then
        previous_hash="$(<"${HASH_FILE}")"
      fi
      [[ "${current_hash}" != "${previous_hash}" ]]
      return
      ;;
    *)
      log "Unsupported SPACECHAT_PUBLISH_MODE=${PUBLISH_MODE}"
      exit 1
      ;;
  esac
}

publish_module() {
  if ! publish_needed; then
    log "Skipping module publish"
    return
  fi

  local args=(
    publish
    "${DB_NAME}"
    --server "${STDB_SERVER_URL}"
    --anonymous
    -y
    --bin-path "${MODULE_WASM}"
  )

  if [[ "${DELETE_DATA_ON_PUBLISH}" == "1" ]]; then
    args+=(--delete-data -y)
  fi

  log "Publishing module to database ${DB_NAME}"
  "${SPACETIME_BIN}" --root-dir "${STDB_ROOT}" "${args[@]}"
  sha256sum "${MODULE_WASM}" | awk '{print $1}' >"${HASH_FILE}"
}

cleanup() {
  set +e

  if [[ -n "${CADDY_PID:-}" ]]; then
    kill "${CADDY_PID}" >/dev/null 2>&1 || true
  fi

  if [[ -n "${STDB_PID:-}" ]]; then
    kill "${STDB_PID}" >/dev/null 2>&1 || true
  fi

  if [[ -n "${RENEW_PID:-}" ]]; then
    kill "${RENEW_PID}" >/dev/null 2>&1 || true
  fi

  wait >/dev/null 2>&1 || true
}

trap cleanup EXIT INT TERM

require_command "${SPACETIME_BIN}"
require_command caddy
require_command sha256sum

if [[ ! -f "${MODULE_WASM}" ]]; then
  log "Missing module wasm at ${MODULE_WASM}"
  exit 1
fi

if [[ -z "${DB_NAME}" ]]; then
  log "SPACECHAT_DB_NAME must not be empty"
  exit 1
fi

if [[ -n "${PUBLIC_IP}" ]]; then
  require_command "${LEGO_BIN}"
fi

if [[ -z "${SITE_HOST}" && "${SITE_ADDRESS}" != :* ]]; then
  log "Set SPACECHAT_PUBLIC_IP or SPACECHAT_DOMAIN, or use SPACECHAT_SITE_ADDRESS=:80"
  exit 1
fi

write_runtime_config

if [[ -n "${PUBLIC_IP}" ]]; then
  issue_initial_ip_cert
fi

write_caddyfile

log "Starting SpacetimeDB"
"${SPACETIME_BIN}" --root-dir "${STDB_ROOT}" start --listen-addr 127.0.0.1:3000 &
STDB_PID=$!

wait_for_spacetimedb
publish_module

log "Starting Caddy on ${SITE_ADDRESS}"
caddy run --config "${CADDYFILE}" --adapter caddyfile &
CADDY_PID=$!

if [[ -n "${PUBLIC_IP}" ]]; then
  renew_loop &
  RENEW_PID=$!
fi

wait -n "${STDB_PID}" "${CADDY_PID}"
exit $?
