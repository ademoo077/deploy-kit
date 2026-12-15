# Kit de déploiement sécurisé multi-plateformes

**Principe : le développeur déploie via Git, jamais via SSH. Il décrit ses conteneurs dans un `docker-compose.yml`, un contrôleur de conformité les valide, la production n'accepte que ce flux.**

```
Dev ──push──> Gitea ──> Woodpecker (VLAN 50 CI/Staging)
                          │ gitleaks · semgrep · tests · build · trivy
                          ├─ branche develop ─> STAGING (automatique)
                          └─ tag v* (protégé) ─> SSH restreint ─> deploy-wrapper ─> PRODUCTION (DMZ)
                                                  (compose-policy.py + healthcheck + rollback)
```

## Qui fait quoi
| Action | Dev | Sécurité (vous) |
|---|---|---|
| Écrire code, Dockerfile, `deploy/docker-compose.yml` | ✅ | revue en PR |
| Déployer sur staging (push `develop`) | ✅ automatique | |
| Déclarer une nouvelle plateforme (domaine, port, secrets) | ❌ | ✅ `new-app.sh` (2 min) |
| Ajouter une image tierce autorisée | demande | ✅ `allowed-images.txt` |
| Mise en production (tag `v*`) | ❌ au départ | ✅ (le dev peut être ajouté à la liste des tags protégés plus tard) |
| SSH / groupe docker / root sur la DMZ | ❌ jamais | ✅ via WireGuard |

## Ce que le dev PEUT faire / NE PEUT PAS faire
- Peut : créer autant de conteneurs, réseaux et volumes nommés qu'il veut dans son compose (app, base, cache, worker…).
- Ne peut pas (refusé automatiquement, avec le motif dans le log CI) : `privileged`, `network_mode`, `docker.sock`, montages hôte hors `./data`, ports autres que `127.0.0.1:<port attribué>`, images hors liste, conteneur root, absence de `healthcheck` ou de `mem_limit`.

## Installation (ordre)
**A. pfSense** — nouveau segment VLAN 50 « CI-STAGING » (10.10.50.0/24) : Gitea, Woodpecker, staging.
- CI → DMZ 10.10.10.10 TCP 22 uniquement ; CI → Internet 80/443 ; CI → autres zones : BLOCK + LOG.
- Management → CI TCP 22/443 ; DMZ → CI : BLOCK.
- Agents Wazuh de la zone CI → Monitoring TCP 1514/1515.
- Pair WireGuard du dev : accès **uniquement** 10.10.50.0/24 TCP 443 (Gitea/Woodpecker), aucun accès DMZ.

**B. Hôte DMZ (et VM staging, même procédure)**
```bash
apt install -y python3-yaml docker-compose-plugin util-linux
adduser --disabled-password --gecos "" deploy        # PAS de groupe docker
install -m 755 server/deploy-wrapper.sh /usr/local/bin/deploy-wrapper
install -m 755 server/compose-policy.py /usr/local/bin/compose-policy.py
install -d /etc/deploy && install -m 644 server/allowed-images.txt /etc/deploy/
install -m 440 server/sudoers-deploy /etc/sudoers.d/deploy && visudo -cf /etc/sudoers.d/deploy
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
# générer sur la CI: ssh-keygen -t ed25519 -f prod_key ; coller la clé publique dans authorized_keys (voir exemple)
# /etc/ssh/sshd_config: Match User deploy / PasswordAuthentication no / AllowTcpForwarding no
install -d -m 755 /opt/apps
./server/new-app.sh homti-event event.exemple.dz 3101   # une fois par plateforme
```

**C. Gitea** : branche `main` protégée (PR + 1 approbation = vous) ; **tags protégés `v*`** (liste autorisée = vous seule).

**D. Woodpecker** : activer le dépôt ; « Trusted → volumes » (réservé à l'admin, le dev ne peut pas le changer) ; secrets `staging_*` limités à l'événement *push*, secrets `prod_*` limités à l'événement *tag* ; `known_hosts` = sortie de `ssh-keyscan` vérifiée.

**E. Dépôt de chaque plateforme** : copier `app-template/` (`.woodpecker.yml` à la racine, `docker-compose.yml` dans `deploy/`), adapter MYAPP et le port. Le Dockerfile doit finir par `USER node` (ou équivalent non-root).

## Flux quotidien du dev
1. Branche `feature/x` → PR vers `develop` → CI (secrets, SAST, tests, build, scan image).
2. Merge dans `develop` → déploiement staging automatique.
3. PR `develop` → `main`, approuvée par vous.
4. Vous poussez `git tag v1.4.0 && git push --tags` → production, avec contrôle de santé et retour arrière automatique en cas d'échec.
5. Retour arrière manuel : relancer le pipeline du tag précédent, ou en urgence `SSH_ORIGINAL_COMMAND="rollback homti-event" sudo -E /usr/local/bin/deploy-wrapper`.

Journal des déploiements : `/var/log/deploy.log` (à ingérer dans Wazuh).

## Limites à connaître
- Le contrôleur est un garde-fou, pas un bac à sable : gardez l'hôte et Docker à jour.
- L'accès au `docker.sock` dans la CI est réservé aux dépôts « Trusted » : la VM CI doit rester isolée (VLAN 50) et supervisée.
- Les volumes nommés (base PostgreSQL) ne sont pas sauvegardés automatiquement : ajoutez un `pg_dump` planifié dans les archives Borg.
- Le pipeline n'a pas été exécuté sur une instance Woodpecker réelle : testez d'abord sur staging et épinglez les versions d'images.
