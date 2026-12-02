#!/bin/bash
# =====================================================================
# BANKDOIT · escaneo/zap_api.sh  (#99)
# Corre DENTRO del contenedor oficial de OWASP ZAP (lo lanza
# probar_vulnerabilidades.ps1), conectado a la red de la simulación:
#   1. Levanta la API (modo PostgreSQL) en 127.0.0.1:8000 del contenedor.
#   2. Registra una cuenta de prueba e inicia sesión para escanear también
#      las rutas protegidas con su token.
#   3. Ejecuta zap-api-scan.py (escaneo pasivo + activo) con el OpenAPI de
#      la API y deja los reportes en /zap/wrk.
# Variables: BANKDOIT_PG_IMPAR_DSN, BANKDOIT_PG_PAR_DSN, BANKDOIT_PG_PASSWORD.
# =====================================================================
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 BANKDOIT_BACKEND=postgres
# Dependencias de la API en una carpeta aparte (--target): no se toca el
# Python que usa ZAP; solo el proceso de la API la ve en PYTHONPATH.
DEPS=/tmp/api-deps
pip install -q --disable-pip-version-check --root-user-action=ignore --break-system-packages \
    --target "$DEPS" -r /api/requirements.txt > /zap/wrk/pip.log 2>&1 \
    || { echo "No se pudieron instalar las dependencias de la API"; tail -5 /zap/wrk/pip.log; exit 1; }
cd /api && PYTHONPATH="$DEPS" python3 -m uvicorn app.main:app --host 127.0.0.1 --port 8000 > /zap/wrk/api.log 2>&1 &
for _ in $(seq 1 30); do
    python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health')" 2>/dev/null && break
    sleep 1
done

TOKEN=$(python3 - <<'PY'
import json, secrets, urllib.request
base = "http://127.0.0.1:8000/auth"
alias = "zap-" + secrets.token_hex(3)
clave = secrets.token_urlsafe(18)
def post(ruta, datos):
    peticion = urllib.request.Request(base + ruta, json.dumps(datos).encode(),
                                      {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(peticion))
post("/registro", {"alias": alias, "password": clave, "saldo_inicial": "1000.00"})
sesion = post("/login", {"alias": alias, "password": clave})

# OpenAPI para el escaneo: las rutas usan el usuario de la sesión (si no,
# ZAP pone un id cualquiera y todo responde 404) y se quita /auth/logout,
# que cerraría la sesión del escaneo a la mitad.
uid = str(sesion["usuario_id"])
spec = json.load(urllib.request.urlopen("http://127.0.0.1:8000/openapi.json"))
rutas = {}
for ruta, item in spec["paths"].items():
    if ruta == "/auth/logout":
        continue
    item["parameters"] = [p for p in item.get("parameters", []) if p.get("name") != "usuario_id"]
    for operacion in item.values():
        if isinstance(operacion, dict) and "parameters" in operacion:
            operacion["parameters"] = [p for p in operacion["parameters"] if p.get("name") != "usuario_id"]
    rutas[ruta.replace("{usuario_id}", uid)] = item
spec["paths"] = rutas
spec["servers"] = [{"url": "http://127.0.0.1:8000"}]
json.dump(spec, open("/zap/wrk/openapi_escaneo.json", "w"))
print(sesion["access_token"])
PY
)
[ -n "$TOKEN" ] || { echo "No se pudo iniciar sesión en la API"; tail -20 /zap/wrk/api.log; exit 1; }
echo "API arriba y sesión de prueba lista."

# El token viaja en cada petición del escaneo con el reemplazador de ZAP.
/zap/zap-api-scan.py -t /zap/wrk/openapi_escaneo.json -f openapi -I \
    -r zap_api.html -J zap_api.json -w zap_api.md \
    -z "-config replacer.full_list(0).description=token -config replacer.full_list(0).enabled=true \
        -config replacer.full_list(0).matchtype=REQ_HEADER -config replacer.full_list(0).matchstr=Authorization \
        -config replacer.full_list(0).regex=false -config replacer.full_list(0).replacement=Bearer\ $TOKEN"
echo "ZAP terminó con código $?"
