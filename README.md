# SpaceChatDB

SvelteKit frontend + SpacetimeDB module for a browser voice/video chat demo.

## One-command VPS deploy

This repo now includes a Podman-based deploy flow for Ubuntu 24.04 that:

- builds the frontend as static files
- builds the SpacetimeDB module to `wasm`
- runs Caddy for HTTPS and static hosting
- runs a local self-hosted SpacetimeDB inside the same container
- auto-publishes the module on first boot or when the shipped `wasm` changes

### Important

For microphone/camera access in browsers, use HTTPS.

This repo supports two public deployment modes:

- domain-based HTTPS via Caddy automatic TLS
- IP-only HTTPS via Let's Encrypt IP certificates

For Russia-facing access, the IP-only mode can be preferable because it removes dependency on external wildcard/DNS helper services.

### Prerequisites

1. Clone this repository onto the Ubuntu 24.04 VPS.
2. Make sure ports `80/tcp` and `443/tcp` are reachable.
3. If using the domain mode, point a DNS `A`/`AAAA` record at the VPS.

### Deploy

#### Option A: Public IP only

Requirements:

1. A static public IPv4 on the VPS
2. Ports `80/tcp` and `443/tcp` open to the internet
3. A real email address for the ACME account

Run:

```bash
sudo ./deploy/podman/install-vps.sh --public-ip 203.0.113.10 --email admin@example.com
```

The container will:

1. obtain a Let's Encrypt certificate for the IP
2. start Caddy with that certificate
3. keep renewing the short-lived IP certificate automatically

Open:

```text
https://203.0.113.10
```

#### Option B: Domain

Run this from the repository root on the VPS:

```bash
sudo ./deploy/podman/install-vps.sh --domain chat.example.com --email admin@example.com
```

That script will:

1. install Podman if needed
2. build the image locally on the VPS
3. create persistent volumes
4. write the container env file
5. install and start a systemd service

After that, open:

```text
https://chat.example.com
```

### Update / redeploy

Pull the new code and run the same command again:

```bash
git pull
sudo ./deploy/podman/install-vps.sh --public-ip 203.0.113.10 --email admin@example.com
# or
sudo ./deploy/podman/install-vps.sh --domain chat.example.com --email admin@example.com
```

The service will rebuild the image and restart the container.

### Useful flags

```bash
sudo ./deploy/podman/install-vps.sh --public-ip 203.0.113.10 --email admin@example.com
sudo ./deploy/podman/install-vps.sh --domain chat.example.com --db-name spacechat
sudo ./deploy/podman/install-vps.sh --domain chat.example.com --publish-mode always
sudo ./deploy/podman/install-vps.sh --domain chat.example.com --delete-data
```

Notes:

- `--publish-mode if-changed` is the default.
- `--delete-data` republishes the module with `--delete-data` and wipes database contents.
- `--site-address` and `--public-uri` exist for advanced setups, but the normal domain flow should be enough.
- In IP-only mode, certificates are short-lived and are renewed automatically inside the container.

## Runtime layout

The container exposes:

- `/` -> static Svelte frontend
- `/v1/identity*` -> proxied to local SpacetimeDB
- `/v1/database/<db>/subscribe` -> proxied websocket endpoint to local SpacetimeDB

All other `/v1/*` routes are blocked by Caddy.

## Local frontend dev

```bash
bun install
bun run dev
```

## Local checks

```bash
bun run check
bun run build
cargo build --manifest-path spacetimedb/Cargo.toml --release --target wasm32-unknown-unknown
```

## Files added for deployment

- `deploy/podman/Containerfile`
- `deploy/podman/entrypoint.sh`
- `deploy/podman/install-vps.sh`
- `.dockerignore`
