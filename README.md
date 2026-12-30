# Docker Nginx Image

The following modules are added additionally:

- [nginx-acme](https://nginx.org/en/docs/http/ngx_http_acme_module.html)
- [ngx_brotli](https://github.com/google/ngx_brotli)

## Prepare

1. Set a real ACME contact email in `docker-compose.yml` (`ACME_CONTACT_EMAIL`).
2. Create the runtime directories and fix ownership. The nginx worker runs as
   uid/gid `911`, so the ACME state / challenge directories must be writable by it:

```shell
mkdir -p conf.d ssl acme acme-state logs/nginx html/example.com
sudo chown -R 911:911 acme-state acme
```

## Environment variables

The container entrypoint renders `/etc/nginx/nginx.conf` from
`nginx.conf.template` (via a small `sed` pass, only whitelisted placeholders),
then starts nginx. The template is baked into the image at build time, so after
editing it run `docker compose build` (then `docker compose up -d`) to apply.
Available variables:

| Variable | Default | Description |
| --- | --- | --- |
| `NGINX_WORKER_PROCESSES` | `auto` | `worker_processes` |
| `NGINX_WORKER_CONNECTIONS` | `1024` | `worker_connections` |
| `ACME_CONTACT_EMAIL` | `admin@example.com` | ACME account contact email |
| `NGINX_RESOLVER` | `223.5.5.5 119.29.29.29` | DNS resolver(s) (required by `acme_issuer`); space-separated IPs |

> If you prefer to manage `/etc/nginx/nginx.conf` directly, mount your own file
> at that path (read-only). The entrypoint detects the read-only target and
> skips template rendering.

## Build

```shell
docker compose build
```

Pinned build inputs (all overridable via `--build-arg`):

- nginx `1.31.11` (verified against `NGINX_SHA256`)
- ngx_brotli `53e0fb55f250f48fe80c0ddbf6c0f7103cdbaae1`
- nginx-acme `b203f8e4b693c1c880457487adf669d666b3ef30`
- Rust toolchain `1.101.0` (`RUST_TOOLCHAIN`)

Rust is installed through the [rsproxy.cn](https://rsproxy.cn) mirror
(`RUSTUP_DIST_SERVER` / `RUSTUP_UPDATE_ROOT`), and cargo resolves crates via
the rsproxy crates.io sparse index (`https://rsproxy.cn/index/`).

Alpine package repositories are rewritten to `mirrors.cloud.tencent.com`
(`APK_MIRROR`, overridable via `--build-arg APK_MIRROR=...`; e.g.
`mirrors.ustc.edu.cn`, `repo.huaweicloud.com` or `dl-cdn.alpinelinux.org`).

## Start

```shell
docker compose up -d
```

## Example

Save the following as `conf.d/example.com.conf`:

```conf
server {
    listen 80;
    listen [::]:80;
    server_name example.com;

    location /.well-known/acme-challenge/ {
        root /var/www/acme;
        try_files $uri =404;
    }

    location / {
        return 301 https://$host$request_uri;
    }

    access_log /var/log/nginx/example.com.access.log main;
    error_log /var/log/nginx/example.com.error.log;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    listen 443 quic reuseport;
    listen [::]:443 quic reuseport;
    http2 on;
    server_name example.com;

    acme_certificate letsencrypt;
    ssl_certificate       $acme_certificate;
    ssl_certificate_key   $acme_certificate_key;

    ssl_certificate_cache max=2;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-RSA-AES128-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Frame-Options DENY always;
    add_header X-Content-Type-Options nosniff always;
    add_header Alt-Svc 'h3=":443"; ma=86400' always;

    root /usr/share/nginx/html/example.com;
    index index.html;

    brotli on;
    brotli_static on;
    brotli_comp_level 6;
    brotli_min_length 20;
    brotli_window 512k;
    brotli_types application/atom+xml application/javascript application/json application/vnd.api+json application/rss+xml application/vnd.ms-fontobject application/x-font-opentype application/x-font-truetype application/x-font-ttf application/x-javascript application/xhtml+xml application/xml font/eot font/opentype font/otf font/truetype image/svg+xml image/vnd.microsoft.icon image/x-icon image/x-win-bitmap text/css text/javascript text/plain text/xml;

    gzip on;
    gzip_static on;
    gzip_vary on;
    gzip_min_length 20;
    gzip_comp_level 6;
    gzip_types application/atom+xml application/javascript application/json application/vnd.api+json application/rss+xml application/vnd.ms-fontobject application/x-font-opentype application/x-font-truetype application/x-font-ttf application/x-javascript application/xhtml+xml application/xml font/eot font/opentype font/otf font/truetype image/svg+xml image/vnd.microsoft.icon image/x-icon image/x-win-bitmap text/css text/javascript text/plain text/xml;

    location / {
        try_files $uri $uri/ /index.html;

        location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot|map)$ {
            expires 1y;
            # NOTE: any add_header inside a nested location disables inheritance
            # of the server-level add_header directives, so repeat the security
            # headers here.
            add_header Cache-Control "public, immutable";
            add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
            add_header X-Frame-Options DENY always;
            add_header X-Content-Type-Options nosniff always;
            add_header Alt-Svc 'h3=":443"; ma=86400' always;
        }
    }

    access_log /var/log/nginx/example.com.access.log main;
    error_log /var/log/nginx/example.com.error.log;
}
```

## Clean

```shell
docker image prune -f
```
