# ===== 构建阶段 =====
FROM alpine:3.23.0 AS builder

ARG NGINX_VERSION=1.31.11
ARG NGINX_SHA256=70a9423c0adb82c6092ce2aed7b724c0fb5a50ca15749b1be36f5d76eb19915e
ARG NGX_BROTLI_COMMIT=53e0fb55f250f48fe80c0ddbf6c0f7103cdbaae1
ARG NGINX_ACME_COMMIT=b203f8e4b693c1c880457487adf669d666b3ef30
ARG APK_MIRROR=mirrors.cloud.tencent.com

ENV NGX_ACME_STATE_PREFIX=/var/cache/nginx

# 注意：
# - clang-dev 提供 nginx-acme 的 openssl-sys(bindgen) 所需的 libclang，勿删除。
RUN sed -i "s|dl-cdn.alpinelinux.org|${APK_MIRROR}|g" /etc/apk/repositories && \
    apk add \
    build-base \
    openssl-dev \
    pcre2-dev \
    zlib-dev \
    linux-headers \
    curl \
    git \
    pkgconf \
    clang-dev \
    cmake

# 通过 HTTPS 下载并校验 sha256，避免明文传输与供应链篡改
RUN curl -fsSL "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz" -o /tmp/nginx.tar.gz && \
    echo "${NGINX_SHA256}  /tmp/nginx.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/nginx.tar.gz && \
    rm /tmp/nginx.tar.gz

# 固定 ngx_brotli 提交，保证可复现构建
RUN git clone https://github.com/google/ngx_brotli.git && \
    cd ngx_brotli && \
    git checkout "${NGX_BROTLI_COMMIT}" && \
    git submodule update --init --recursive

# 编译 brotli 静态库：使用官方推荐的 install 目标（同时构建 enc/dec/common 并安装）
RUN cd ngx_brotli/deps/brotli && \
    mkdir out && cd out && \
    cmake -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_C_FLAGS="-Ofast -funroll-loops -ffunction-sections -fdata-sections" \
    -DCMAKE_CXX_FLAGS="-Ofast -funroll-loops -ffunction-sections -fdata-sections" \
    -DCMAKE_INSTALL_PREFIX=./installed .. && \
    cmake --build . --config Release --target install

# 固定 nginx-acme 提交
RUN git clone https://github.com/nginx/nginx-acme.git && \
    cd nginx-acme && \
    git checkout "${NGINX_ACME_COMMIT}"

# nginx-acme 需要 rust 工具链（>= 1.85.0）
# 固定 rust 工具链版本，避免上游更新导致构建漂移
ARG RUST_TOOLCHAIN=1.101.0

# 使用 rsproxy.cn 镜像下载 rust 工具链与 rustup 更新清单
ENV RUSTUP_DIST_SERVER="https://rsproxy.cn"
ENV RUSTUP_UPDATE_ROOT="https://rsproxy.cn/rustup"
# 注意：rustup-init 的输出必须重定向到文件，避免海量进度输出直连 BuildKit
# 导致构建层在 downloading components 处挂起（实测可稳定复现）。
RUN curl --proto '=https' --tlsv1.2 -sSf https://rsproxy.cn/rustup-init.sh | sh -s -- -y --no-modify-path --profile minimal --default-toolchain "${RUST_TOOLCHAIN}" > /tmp/rustup-init.log 2>&1 || { tail -100 /tmp/rustup-init.log; exit 1; }; \
    tail -3 /tmp/rustup-init.log && rm -f /tmp/rustup-init.log
ENV PATH="/root/.cargo/bin:${PATH}"
ENV RUSTFLAGS="-C target-feature=-crt-static"

# 使用 rsproxy.cn 的 crates.io 稀疏索引镜像加速 cargo 依赖下载
RUN mkdir -p /root/.cargo && printf '%s\n' \
    '[source.crates-io]' \
    'replace-with = "rsproxy-sparse"' \
    '[source.rsproxy-sparse]' \
    'registry = "sparse+https://rsproxy.cn/index/"' \
    '[net]' \
    'git-fetch-with-cli = true' \
    > /root/.cargo/config.toml

RUN cd nginx-${NGINX_VERSION} && \
    export CFLAGS="-Ofast -flto -funroll-loops -ffunction-sections -fdata-sections" && \
    export LDFLAGS="-Wl,-s -Wl,-Bsymbolic -Wl,--gc-sections" && \
    ./configure \
    --prefix=/etc/nginx \
    --sbin-path=/usr/sbin/nginx \
    --modules-path=/usr/lib/nginx/modules \
    --conf-path=/etc/nginx/nginx.conf \
    --error-log-path=/var/log/nginx/error.log \
    --http-log-path=/var/log/nginx/access.log \
    --pid-path=/var/run/nginx.pid \
    --lock-path=/var/run/nginx.lock \
    --http-client-body-temp-path=/var/cache/nginx/client_temp \
    --http-proxy-temp-path=/var/cache/nginx/proxy_temp \
    --http-fastcgi-temp-path=/var/cache/nginx/fastcgi_temp \
    --http-uwsgi-temp-path=/var/cache/nginx/uwsgi_temp \
    --http-scgi-temp-path=/var/cache/nginx/scgi_temp \
    --with-pcre \
    --with-http_ssl_module \
    --with-http_v2_module \
    --with-http_v3_module \
    --with-http_realip_module \
    --with-http_addition_module \
    --with-http_sub_module \
    --with-http_dav_module \
    --with-http_flv_module \
    --with-http_mp4_module \
    --with-http_gunzip_module \
    --with-http_gzip_static_module \
    --with-http_random_index_module \
    --with-http_secure_link_module \
    --with-http_stub_status_module \
    --with-http_auth_request_module \
    --with-threads \
    --with-stream \
    --with-stream_ssl_module \
    --with-stream_realip_module \
    --with-http_slice_module \
    --with-file-aio \
    --with-compat \
    --add-module=../ngx_brotli \
    --add-module=../nginx-acme && \
    make -j"$(nproc)" && make install

FROM alpine:3.23.0

# pcre2 / openssl / zlib / libgcc 为 nginx 与 nginx-acme 运行时依赖。
# ca-certificates 为 nginx-acme 通过 OpenSSL 校验 Let's Encrypt 服务端证书所必需
ARG APK_MIRROR=mirrors.cloud.tencent.com
RUN sed -i "s|dl-cdn.alpinelinux.org|${APK_MIRROR}|g" /etc/apk/repositories && \
    apk add \
    pcre2 \
    openssl \
    zlib \
    libgcc \
    ca-certificates

# 固定 uid/gid 为 911，便于宿主机 bind mount 目录授权一致
RUN addgroup -S -g 911 nginx && \
    adduser -D -S -u 911 -h /var/cache/nginx -s /sbin/nologin -G nginx nginx

COPY --from=builder /usr/sbin/nginx /usr/sbin/nginx
COPY --from=builder /etc/nginx /etc/nginx
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
COPY nginx.conf.template /etc/nginx/templates/nginx.conf.template

RUN chmod +x /usr/local/bin/docker-entrypoint.sh && \
    mkdir -p /etc/nginx/conf.d /var/cache/nginx /var/log/nginx /var/run /var/www/acme && \
    chown -R nginx:nginx /var/cache/nginx /var/log/nginx /var/run /var/www/acme /etc/nginx

EXPOSE 80 443 443/udp

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD pidof nginx > /dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]
