#!/usr/bin/env bash
# À exécuter en root PAR LA SÉCURITÉ pour déclarer une nouvelle plateforme.
# Usage: new-app.sh <app> <domaine> <port-local>     ex: new-app.sh homti-event event.exemple.dz 3101
set -euo pipefail
APP=${1:?app}; DOMAIN=${2:?domaine}; PORT=${3:?port local}
[[ "$APP" =~ ^[a-z][a-z0-9-]{1,30}$ ]] || { echo "nom d'app invalide" >&2; exit 1; }
[[ "$DOMAIN" =~ ^[a-z0-9.-]+$ ]]        || { echo "domaine invalide" >&2; exit 1; }
[[ "$PORT" =~ ^[0-9]{4,5}$ ]]           || { echo "port invalide" >&2; exit 1; }
B=/opt/apps/$APP
[[ ! -e "$B" ]] || { echo "$APP existe déjà" >&2; exit 1; }
install -d -m 750 "$B" "$B/data"
echo "$PORT" > "$B/port"
( umask 077; printf 'POSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 24)" > "$B/.env" )
cat > "/etc/nginx/sites-available/$APP.conf" <<EOF2
server {
    listen 80;
    server_name $DOMAIN;
    location / {
        proxy_pass http://127.0.0.1:$PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF2
ln -sf "/etc/nginx/sites-available/$APP.conf" "/etc/nginx/sites-enabled/$APP.conf"
nginx -t && systemctl reload nginx
echo "OK. Reste à faire: certbot --nginx -d $DOMAIN --redirect, puis ajouter HSTS/CSP dans le vhost."
