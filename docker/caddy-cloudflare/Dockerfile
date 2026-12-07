# Build stage: build Caddy with extra plugins
FROM caddy:builder AS builder

# cloudflare: DNS challenge for wildcard certificates
# caddy-cloudflare-ip: the `cloudflare` trusted_proxies source (the Caddyfile global block)
RUN xcaddy build \
    --with github.com/caddy-dns/cloudflare \
    --with github.com/WeidiDeng/caddy-cloudflare-ip

# Final stage: use official Caddy base and copy custom binary
FROM caddy:latest

COPY --from=builder /usr/bin/caddy /usr/bin/caddy
