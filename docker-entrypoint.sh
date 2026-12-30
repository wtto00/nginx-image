#!/bin/sh
set -eu

# 从模板生成 /etc/nginx/nginx.conf（仅替换白名单占位符，避免误伤 nginx 变量）
TEMPLATE="/etc/nginx/templates/nginx.conf.template"
TARGET="/etc/nginx/nginx.conf"

NGINX_WORKER_PROCESSES="${NGINX_WORKER_PROCESSES:-auto}"
NGINX_WORKER_CONNECTIONS="${NGINX_WORKER_CONNECTIONS:-1024}"
ACME_CONTACT_EMAIL="${ACME_CONTACT_EMAIL:-admin@example.com}"
NGINX_RESOLVER="${NGINX_RESOLVER:-223.5.5.5 119.29.29.29}"

if [ "$ACME_CONTACT_EMAIL" = "admin@example.com" ] || \
   [ "$ACME_CONTACT_EMAIL" = "user@email.com" ]; then
    echo "WARNING: ACME_CONTACT_EMAIL 仍是示例占位符 (${ACME_CONTACT_EMAIL})，请替换为真实邮箱。" >&2
fi

# 当目标不存在或被以只读方式挂载时，跳过生成（尊重用户自行挂载的 nginx.conf）
if [ -f "$TEMPLATE" ] && [ -w "$TARGET" ]; then
    sed \
        -e "s|__NGINX_WORKER_PROCESSES__|${NGINX_WORKER_PROCESSES}|g" \
        -e "s|__NGINX_WORKER_CONNECTIONS__|${NGINX_WORKER_CONNECTIONS}|g" \
        -e "s|__ACME_CONTACT_EMAIL__|${ACME_CONTACT_EMAIL}|g" \
        -e "s|__NGINX_RESOLVER__|${NGINX_RESOLVER}|g" \
        "$TEMPLATE" > "$TARGET"
fi

exec "$@"
