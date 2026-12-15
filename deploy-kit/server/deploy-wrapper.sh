#!/usr/bin/env bash
# /usr/local/bin/deploy-wrapper — commande forcée SSH, exécutée en root via sudo.
# Le développeur / la CI n'ont JAMAIS le groupe docker (équivalent root).
set -euo pipefail
umask 077
APPS=/opt/apps
POLICY=/usr/local/bin/compose-policy.py
LOG=/var/log/deploy.log

die() { echo "ERREUR: $*" >&2; exit 1; }
SRC=${SSH_CONNECTION:-local}; SRC=${SRC%% *}
log() { echo "$(date -Is) from=$SRC $*" >> "$LOG"; }

read -r -a ARGS <<< "${SSH_ORIGINAL_COMMAND:-}"
CMD="${ARGS[0]:-}"; APP="${ARGS[1]:-}"; TAG="${ARGS[2]:-}"
[[ "$CMD" =~ ^(release|rollback|status|logs)$ ]] || die "usage: release|rollback|status|logs <app> [tag]"
[[ "$APP" =~ ^[a-z][a-z0-9-]{1,30}$ ]]           || die "nom d'application invalide"
B="$APPS/$APP"
[[ -d "$B" && -f "$B/port" ]] || die "application non déclarée (demander à la sécurité: new-app.sh)"
cd "$B"
exec 9>"/var/lock/deploy-$APP.lock"; flock -n 9 || die "un déploiement est déjà en cours"
[[ -n "$TAG" ]] || TAG=$(cat current.tag 2>/dev/null || echo none)
[[ "$TAG" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "tag invalide"
export TAG
DC=(docker compose -p "$APP" -f "$B/docker-compose.yml" --env-file "$B/.env")

wait_healthy() {
  local i ids st
  for i in $(seq 1 30); do
    ids=$("${DC[@]}" ps -q 2>/dev/null || true)
    if [[ -n "$ids" ]]; then
      st=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' $ids | sort -u)
      [[ "$st" == "running healthy" ]] && return 0
    fi
    sleep 5
  done
  return 1
}

release() {
  local T prev
  T=$(mktemp -d /var/tmp/release.XXXXXX); trap 'rm -rf "$T"' EXIT
  head -c 2147483648 > "$T/release.tar"
  [[ "$(tar -tf "$T/release.tar" | sort | tr '\n' ' ')" == "docker-compose.yml image.tar " ]] \
    || die "archive invalide (attendu: docker-compose.yml + image.tar uniquement)"
  tar -xf "$T/release.tar" -C "$T" --no-same-owner --no-same-permissions docker-compose.yml image.tar
  for f in docker-compose.yml image.tar; do [[ -f "$T/$f" && ! -L "$T/$f" ]] || die "$f invalide"; done
  python3 "$POLICY" "$APP" "$T/docker-compose.yml" || die "compose non conforme à la politique de sécurité"
  tar -xOf "$T/image.tar" manifest.json | python3 -c '
import json, sys
app = sys.argv[1]
for m in json.load(sys.stdin):
    tags = m.get("RepoTags") or []
    if not tags: sys.exit("image sans tag")
    for t in tags:
        if not t.startswith("wilaya/%s:" % app): sys.exit("tag interdit: " + t)
' "$APP" || die "tags d'image non conformes (attendu wilaya/$APP:*)"
  docker load -q -i "$T/image.tar" > /dev/null
  prev=$(cat current.tag 2>/dev/null || true)
  [[ -f docker-compose.yml ]] && cp -f docker-compose.yml docker-compose.yml.prev
  install -m 640 "$T/docker-compose.yml" docker-compose.yml
  "${DC[@]}" up -d --remove-orphans
  if wait_healthy; then
    [[ -n "$prev" ]] && echo "$prev" > previous.tag
    echo "$TAG" > current.tag
    log "release $APP $TAG OK"; echo "OK: $APP:$TAG déployé et sain"
  else
    echo "ÉCHEC du contrôle de santé — retour arrière" >&2
    if [[ -n "$prev" && -f docker-compose.yml.prev ]]; then
      install -m 640 docker-compose.yml.prev docker-compose.yml; export TAG="$prev"
      "${DC[@]}" up -d --remove-orphans
    else
      "${DC[@]}" down
    fi
    log "release $APP $TAG ROLLBACK"; exit 1
  fi
}

rollback() {
  [[ -f previous.tag && -f docker-compose.yml.prev ]] || die "pas de version précédente"
  TAG=$(cat previous.tag); export TAG
  install -m 640 docker-compose.yml.prev docker-compose.yml
  "${DC[@]}" up -d --remove-orphans
  wait_healthy || die "rollback non sain: intervention manuelle requise"
  echo "$TAG" > current.tag; rm -f previous.tag docker-compose.yml.prev
  log "rollback $APP -> $TAG"; echo "OK: retour à $APP:$TAG"
}

case "$CMD" in
  release)  release ;;
  rollback) rollback ;;
  status)   "${DC[@]}" ps ;;
  logs)     "${DC[@]}" logs --tail 200 --no-color ;;
esac
