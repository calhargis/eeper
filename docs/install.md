# Installing eeper

> Phase 0 status: this brings up a **secure, empty, login-gated** stack (no
> camera/monitoring features yet — those arrive in Phase 1+).

## Prerequisites

- An amd64 or arm64 Linux host (Raspberry Pi 4/5, a NAS, an old laptop, a mini-PC, or a VM)
- **Docker** + Compose v2
- `openssl` (to generate secrets)

## Install

```bash
git clone https://github.com/calhargis/eeper.git
cd eeper/deploy
./install.sh
```

`install.sh`:

1. checks prerequisites,
2. generates random secrets into `deploy/.env` (there are **no default credentials**),
3. builds the images and starts the `core` stack (Caddy, API, TimescaleDB, web),
4. extracts the local CA certificate to `deploy/eeper-local-ca.crt`, and
5. prints the first-boot wizard URL.

It is safe to re-run — existing secrets in `deploy/.env` are preserved.

## Trust the local CA, then finish setup

eeper serves HTTPS with a **locally generated CA** (Caddy's internal issuer), so
LAN traffic is encrypted. Trust `deploy/eeper-local-ca.crt` on each device that
will view the monitor — see [docs/testing/m0.2-ca-trust.md](./testing/m0.2-ca-trust.md).

Then open the printed URL (e.g. `https://localhost/` in dev, or
`https://<your-domain>/`) and complete the **first-boot wizard**: it forces you
to create an admin account. Until you do, every protected endpoint returns 401.

## Configuration (`deploy/.env`)

| Variable                                 | Purpose                                                         |
| ---------------------------------------- | --------------------------------------------------------------- |
| `EEPER_DOMAIN`                           | Hostname/IP Caddy serves and issues the local-CA cert for       |
| `EEPER_BIND_ADDR`                        | Host interface Caddy binds to (set to your LAN IP for LAN-only) |
| `EEPER_HTTP_PORT` / `EEPER_HTTPS_PORT`   | Published ports (default 80 / 443)                              |
| `POSTGRES_PASSWORD` / `EEPER_SECRET_KEY` | Generated secrets — never edit by hand                          |
| `EEPER_APNS_*`                           | Optional iPhone nudges, off by default (see below)              |

## iPhone nudges (optional)

eeper can send its nudges to an iPhone app through Apple's push service (APNs). This is
**off by default**. The iPhone app itself comes later: until then, a phone gets nudges
through Web Push in the installed web app.

What turning it on means:

- **Your eeper host calls Apple.** For each nudge the api connects out to Apple. Nothing
  connects in, and no port is opened.
- **Apple sees the fixed nudge text, the kind of nudge, an event number, the time, which
  phone it is for, your developer account and your IP address.** The text is one of
  eeper's fixed lines, such as "Sound in the nursery". Apple gets no camera name, no clip
  and no picture.
- **You need a paid Apple developer account.** eeper signs each push with your own key.
  There is no shared key.

To turn it on:

1. In your Apple developer account, create a key for the Apple Push Notifications service
   and download its `.p8` file. Note the Key ID of the key and your Team ID.
2. Copy the `.p8` file to the eeper host. In the `eeper` folder, let the api's user (uid
   `10001`) read it, and nobody else:

   ```bash
   sudo mkdir -p deploy/secrets
   sudo cp AuthKey_ABC123DEFG.p8 deploy/secrets/
   sudo chown 10001 deploy/secrets/AuthKey_ABC123DEFG.p8
   sudo chmod 400 deploy/secrets/AuthKey_ABC123DEFG.p8
   ```

3. Add these four lines to `deploy/.env`, with your own values. The key path is the full
   path on the host. The topic is the bundle id of your app.

   ```bash
   EEPER_APNS_KEY_PATH=/home/pi/eeper/deploy/secrets/AuthKey_ABC123DEFG.p8
   EEPER_APNS_KEY_ID=ABC123DEFG
   EEPER_APNS_TEAM_ID=TEAM123456
   EEPER_APNS_TOPIC=com.example.eeper
   ```

4. Start the stack again: `sudo ./eeper-up.sh` in `deploy/`.

If one of the four is missing, or the api cannot read the key, iPhone nudges stay off
and everything else works as before. The push toggle, quiet hours and the limit of one
nudge per camera per minute apply to the iPhone in the same way as to Web Push. After
downtime, eeper does not send a nudge that is more than 10 minutes old to the iPhone.

## Security posture (defaults)

- **Nothing is exposed to the internet.** Only Caddy publishes ports; the API and
  database have no host ports and the database sits on an internal-only network.
  For remote access use WireGuard/Tailscale — **never** port-forward (Master Plan §8).
- **TLS everywhere**, including LAN, via the local CA.
- **Every container** runs non-root on a read-only root filesystem with all Linux
  capabilities dropped.
- **No default credentials** anywhere; the first-boot wizard forces admin creation.
