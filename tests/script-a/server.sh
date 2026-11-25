#!/bin/sh
set -eu
mkdir -p /www /data /etc/nginx/conf.d
echo healthy > /www/healthz
echo LogOps P02 fixture > /www/index.html
touch /data/web-started
cat > /etc/nginx/conf.d/default.conf <<'EOF'
server {
    listen 8080;
    root /www;
    location / {
        try_files $uri $uri/ =404;
    }
}
EOF
exec nginx -g 'daemon off;'
