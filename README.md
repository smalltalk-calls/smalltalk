# Smalltalk

Smalltalk is a self-hosted voice and video calling service that is simple to deploy and maintain, fast, and light on system
resources.

It ships as a single binary: web app, media server and database included.

![A call in Smalltalk: a shared screen, cameras and the chat](images/call.png)

## Quick start

<!-- e2e: install -->
```bash
curl -fsSL https://github.com/smalltalk-calls/smalltalk/releases/latest/download/get-smalltalk.sh | sudo sh
```

The installer checks the system, asks a few questions (Docker or systemd, domain, ports), starts Smalltalk and prints its
address, the link to the admin panel, the login and the password.

Run the same command later to update, reinstall or remove Smalltalk.

By downloading or using Smalltalk, you agree to the [license](LICENSE).

## Requirements

- Linux, amd64 or arm64
- Docker 25+ with Compose, or systemd 235+
- Port 443, TCP and UDP. Without UDP calls still work, with lower quality on poor networks

## Manual installation

### docker run

<!-- e2e: docker-run -->
```bash
docker run -d --name smalltalk --restart unless-stopped -p 443:443/tcp -p 443:443/udp -v smalltalk:/data ghcr.io/smalltalk-calls/smalltalk
```

<!-- e2e: docker-logs -->
```bash
docker logs smalltalk
```

The second command shows the admin password. Settings are passed as variables: `-e SMALLTALK_SITE=talk.example.com`.

### Docker Compose

<!-- e2e: docker-install -->
```bash
mkdir -p smalltalk && cd smalltalk
curl -fsSLO https://github.com/smalltalk-calls/smalltalk/releases/latest/download/compose.yaml
docker compose up -d --wait
docker compose logs
```

### Unattended

`docker` or `systemd` after the installer command skips the questions. Options go after it:

```bash
curl -fsSL https://github.com/smalltalk-calls/smalltalk/releases/latest/download/get-smalltalk.sh | sudo sh -s -- docker -site talk.example.com
```

## Configuration

| Variable | Description |
|---|---|
| `SMALLTALK_SITE=talk.example.com` | Let's Encrypt certificate for a domain or public IP. Requires TCP 443 |
| `SMALLTALK_BEHIND_PROXY=true` | HTTPS is handled by a reverse proxy |
| `SMALLTALK_TRUSTED_PROXY=192.168.1.5` | Proxy address or network to take visitor addresses from |
| `SMALLTALK_VOICE_ADDRESS=203.0.113.5:443` | Public address for voice, if it differs from the site. `:6565` changes only the port |

Ports:

| | Compose | systemd |
|---|---|---|
| Site | `SMALLTALK_PORT=8443` | `SMALLTALK_LISTEN=:8443` |
| Separate port for voice | `SMALLTALK_VOICE_PORT=6565` | `SMALLTALK_VOICE_LISTEN=:6565` |

Where to set them:

- **Compose:** `.env` next to `compose.yaml` (`/opt/smalltalk` if you used the installer), then `docker compose up -d`
- **systemd:** `/etc/smalltalk.env`, then `sudo systemctl restart smalltalk`
- **docker run:** `-e` for variables, `-p` for ports

With systemd, a server with a public IP gets a certificate for that IP automatically.

## Reverse proxy

1. Set `SMALLTALK_BEHIND_PROXY=true`.
2. Enable WebSocket in the proxy. In Nginx Proxy Manager this is “Websockets Support”.
3. In the admin panel, open “Connection” and press “Trust” so that Smalltalk sees real visitor addresses.
4. Forward UDP from the router directly to Smalltalk, on the same port as the site. Without it voice goes through the proxy
   with higher latency and requires Safari 26+, Firefox 130+ (except Android) or a Chromium-based browser.

Nginx Proxy Manager, Caddy and Traefik send the required headers by default. For plain nginx, add them next to `proxy_pass`:

```nginx
proxy_set_header Host $http_host;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_http_version 1.1;
proxy_set_header Upgrade $http_upgrade;
proxy_set_header Connection "upgrade";
```

### Separate voice port

To expose only voice and keep the site behind the proxy, set a separate voice port, for example 6565, and forward it to
Smalltalk, TCP and UDP. Any free port works except the port of the site (443 in Docker).

If the public port or server is different, forward it with a router rule, an nginx `stream` block or “Streams” in Nginx Proxy
Manager. Then set “Outer address” on the “Connection” tab to `:port`, or to `address:port` if the domain points to another
server, such as Cloudflare.

## Maintenance

### Update

<!-- e2e: update -->
```bash
curl -fsSL https://github.com/smalltalk-calls/smalltalk/releases/latest/download/get-smalltalk.sh | sudo sh
```

Choose “Update”. The installer backs up the data, updates Smalltalk and rolls back if the new version does not start. Backups are in
`/opt/smalltalk/backups` (Docker) or `/var/backups/smalltalk` (systemd).

To update Compose by hand, [back up](#back-up) the data and run:

<!-- e2e: docker-update -->
```bash
docker compose pull
docker compose up -d --wait
```

For `docker run`, back up the data, run `docker pull ghcr.io/smalltalk-calls/smalltalk` and `docker rm -f smalltalk`, then repeat
the installation command. The data stays in the volume.

To pin a version in Compose, add `SMALLTALK_IMAGE=ghcr.io/smalltalk-calls/smalltalk:v1.0.0` to `.env`.

### Reinstall or remove

Run the installer again and choose “Reinstall with other settings” or “Remove”. Both keep the data unless you choose otherwise.

### Reset the admin password

Docker:

<!-- e2e: docker-password -->
```bash
docker exec smalltalk /smalltalk admin reset
```

systemd:

<!-- e2e: systemd-password -->
```bash
sudo smalltalk admin reset -data /var/lib/smalltalk
```

### Back up

All data is in one file. It contains secrets, so store the copy securely.

Docker:

<!-- e2e: docker-copy -->
```bash
docker stop smalltalk
docker cp smalltalk:/data/smalltalk.db smalltalk-copy.db
docker start smalltalk
```

systemd:

<!-- e2e: systemd-copy -->
```bash
sudo systemctl stop smalltalk
sudo cp /var/lib/smalltalk/smalltalk.db smalltalk-copy.db
sudo systemctl start smalltalk
```

### Restore

Docker:

<!-- e2e: docker-restore -->
```bash
docker stop smalltalk
docker cp smalltalk-copy.db smalltalk:/data/smalltalk.db
docker start smalltalk
```

systemd:

<!-- e2e: systemd-restore -->
```bash
sudo systemctl stop smalltalk
sudo cp smalltalk-copy.db /var/lib/smalltalk/smalltalk.db
sudo systemctl start smalltalk
```

## Troubleshooting

- **Server does not start:** see `docker logs smalltalk` or `journalctl -u smalltalk`.
- **No sound:** open “Connection” in the admin panel from a phone on mobile data and press “Check”.
- **Need help:** download the diagnostic report on the “Server” tab. It contains no names, addresses or passwords.
