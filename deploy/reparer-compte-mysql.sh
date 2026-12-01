#!/bin/bash
# Realigne uniquement le compte MySQL de cette application.
# Ne redémarre pas MySQL : les autres applications du serveur restent en service.
set -euo pipefail

ENV_FILE="/etc/aubm-imprimantes.env"
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Lancez ce script avec sudo." >&2
  exit 1
fi
if [[ ! -f "$ENV_FILE" ]]; then
  echo "Fichier absent : $ENV_FILE" >&2
  exit 1
fi

python3 - "$ENV_FILE" <<'PY'
import subprocess
import sys

env = {}
with open(sys.argv[1], encoding="utf-8") as handle:
    for line in handle:
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        env[key.strip()] = value.strip().strip('"').strip("'")

user = env.get("AUBM_DB_USER", "")
name = env.get("AUBM_DB_NAME", "")
password = env.get("AUBM_DB_PASSWORD", "")
if not user.replace("_", "").isalnum() or not name.replace("_", "").isalnum():
    raise SystemExit("Nom de base ou de compte invalide.")
if not password or any(char in password for char in "\n\r\x00"):
    raise SystemExit("Mot de passe MySQL absent ou invalide.")

quoted = password.replace("\\", "\\\\").replace("'", "''")

def run(sql):
    return subprocess.run(
        ["mysql", "--protocol=socket", "-uroot", "--default-character-set=utf8mb4"],
        input=sql + "\n",
        text=True,
        capture_output=True,
    )

errors = []
for host in ("localhost", "127.0.0.1"):
    account = f"'{user}'@'{host}'"
    run(f"CREATE USER IF NOT EXISTS {account} IDENTIFIED BY '{quoted}'")
    altered = False
    last = ""
    for statement in (
        f"ALTER USER {account} IDENTIFIED BY '{quoted}'",
        f"ALTER USER {account} IDENTIFIED WITH mysql_native_password BY '{quoted}'",
        f"ALTER USER {account} IDENTIFIED VIA mysql_native_password USING PASSWORD('{quoted}')",
    ):
        result = run(statement)
        if result.returncode == 0:
            altered = True
            break
        last = (result.stderr or result.stdout or "").strip()
    granted = run(f"GRANT SELECT, INSERT, UPDATE, DELETE ON `{name}`.* TO {account}")
    if not altered or granted.returncode != 0:
        errors.append(last or (granted.stderr or "").strip() or f"compte {account} inchangé")

flush = run("FLUSH PRIVILEGES")
if errors or flush.returncode != 0:
    print(errors[-1] if errors else (flush.stderr or "").strip(), file=sys.stderr)
    raise SystemExit(1)
print("Compte MySQL de l'application realigne, sans redemarrage de MySQL.")
PY

if command -v systemctl >/dev/null 2>&1 && systemctl cat aubm-imprimantes >/dev/null 2>&1; then
  systemctl restart aubm-imprimantes
  sleep 1
fi

if curl -fsS "http://127.0.0.1:${AUBM_PORT:-8765}/api/health" >/dev/null; then
  echo "L'application répond."
else
  echo "Le compte est à jour, mais l'application ne répond pas encore." >&2
  echo "sudo systemctl restart aubm-imprimantes" >&2
  exit 1
fi
