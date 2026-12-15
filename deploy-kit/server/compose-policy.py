#!/usr/bin/env python3
"""Valide le docker-compose.yml d'une plateforme avant déploiement.
Usage: compose-policy.py <app> <docker-compose.yml>   (code 1 + motifs sur stderr)"""
import fnmatch, os, re, sys
import yaml

APPS = os.environ.get("DEPLOY_APPS_DIR", "/opt/apps")
ALLOWED_FILE = os.environ.get("DEPLOY_ALLOWED", "/etc/deploy/allowed-images.txt")
app, path = sys.argv[1], sys.argv[2]
base = f"{APPS}/{app}"
port = open(f"{base}/port").read().strip()
allowed = [l.strip() for l in open(ALLOWED_FILE) if l.strip() and not l.startswith("#")]
FORBIDDEN = {"privileged", "network_mode", "pid", "ipc", "uts", "userns_mode", "cap_add",
             "devices", "sysctls", "cgroup_parent", "cgroup", "container_name", "extra_hosts",
             "volumes_from", "group_add", "external_links", "runtime", "build"}
errs = []
doc = yaml.safe_load(open(path)) or {}
if not isinstance(doc, dict) or not doc.get("services"):
    sys.exit("compose vide ou sans services")
for k in doc:
    if k not in ("services", "networks", "volumes", "name"):
        errs.append(f"clé racine interdite: {k}")
declared = set((doc.get("networks") or {}).keys())
for n, v in (doc.get("networks") or {}).items():
    v = v or {}
    if v.get("external") or v.get("driver", "bridge") != "bridge" or v.get("driver_opts") or v.get("name"):
        errs.append(f"réseau '{n}': seul un réseau bridge local simple est autorisé")
for n, v in (doc.get("volumes") or {}).items():
    v = v or {}
    if v.get("external") or v.get("driver", "local") != "local" or v.get("driver_opts") or v.get("name"):
        errs.append(f"volume '{n}': volume nommé local simple uniquement")

for name, s in doc["services"].items():
    p = f"service '{name}': "
    for k in sorted(FORBIDDEN & set(s)):
        errs.append(p + f"option interdite '{k}'")
    img = str(s.get("image", ""))
    own = img.startswith(f"wilaya/{app}:")
    if not own and not any(fnmatch.fnmatch(img, a) for a in allowed):
        errs.append(p + f"image non autorisée '{img}' (demander l'ajout à la sécurité)")
    if own:
        if str(s.get("user", "")).split(":")[0] in ("", "0", "root"):
            errs.append(p + "'user' non-root obligatoire")
        if s.get("read_only") is not True:
            errs.append(p + "read_only: true obligatoire")
        if "ALL" not in (s.get("cap_drop") or []):
            errs.append(p + "cap_drop: [ALL] obligatoire")
    so = s.get("security_opt") or []
    if so and so != ["no-new-privileges:true"]:
        errs.append(p + "security_opt: seul no-new-privileges:true est autorisé")
    hc = s.get("healthcheck")
    if not hc or hc.get("disable"):
        errs.append(p + "healthcheck obligatoire")
    lim = s.get("mem_limit") or (((s.get("deploy") or {}).get("resources") or {}).get("limits") or {}).get("memory")
    if not lim:
        errs.append(p + "mem_limit obligatoire (hôte partagé entre plateformes)")
    ef = s.get("env_file")
    if ef is not None and (([ef] if isinstance(ef, str) else ef) not in (['.env'], ['./.env'])):
        errs.append(p + "env_file: uniquement .env")
    nets = s.get("networks") or []
    for n in (nets if isinstance(nets, list) else nets.keys()):
        if n not in declared:
            errs.append(p + f"réseau '{n}' non déclaré dans ce fichier")
    for pt in s.get("ports") or []:
        if not re.fullmatch(rf"127\.0\.0\.1:{port}:\d{{1,5}}(/tcp)?", str(pt)):
            errs.append(p + f"port '{pt}' interdit (seul 127.0.0.1:{port}:<port> est attribué)")
    for v in s.get("volumes") or []:
        if isinstance(v, dict):
            typ, src = v.get("type"), str(v.get("source", ""))
        else:
            src = str(v).split(":")[0]
            typ = "bind" if re.match(r"[/.~]", src) else "volume"
        if typ == "bind":
            real = os.path.normpath(src if src.startswith("/") else os.path.join(base, src))
            if not (real == f"{base}/data" or real.startswith(f"{base}/data/")):
                errs.append(p + f"montage hôte '{src}' interdit (seul ./data/ est autorisé)")
        elif typ not in ("volume", "tmpfs"):
            errs.append(p + f"type de volume '{typ}' interdit")

if errs:
    print("\n".join("✗ " + e for e in errs), file=sys.stderr)
    sys.exit(1)
print("compose conforme")
