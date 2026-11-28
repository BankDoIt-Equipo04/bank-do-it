#!/usr/bin/env bash
# =====================================================================
# BANKDOIT · ci/levantar_ci.sh  (#63)
# Levanta en una sola máquina (GitHub Actions) los dos fragmentos con sus
# réplicas, TLS, cifrado en reposo y el acceso de la API, igual que
# levantar_y_probar.ps1 + configurar_acceso_api.ps1, pero en bash.
# Genera un .env con contraseñas aleatorias si no existe.
# Variables opcionales: BANKDOIT_PROYECTO, BANKDOIT_PREFIJO, puertos y
# subred (las mismas del docker-compose.yml).
# =====================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1            # para poder probarlo también desde Git Bash
cd "$(dirname "$0")/.."              # database/distribuido
PROYECTO="${BANKDOIT_PROYECTO:-bankdoit-ci}"
P="${BANKDOIT_PREFIJO:-}"
A="${P}nodo-a-primario-impar"; AR="${P}nodo-a-replica-par"
B="${P}nodo-b-primario-par";   BR="${P}nodo-b-replica-impar"
compose=(docker compose -p "$PROYECTO" --profile nodo-a --profile nodo-b)
aleatoria() { python3 -c 'import secrets; print(secrets.token_urlsafe(24))' 2>/dev/null || python -c 'import secrets; print(secrets.token_urlsafe(24))'; }
q() { docker exec "$1" psql -U bankdoit -d bankdoit -tAqX -c "$2"; }
esperar() {  # esperar <descripción> <segundos> <comando...>
    local desc="$1" limite=$(( $(date +%s) + $2 )); shift 2
    until "$@" > /dev/null 2>&1; do
        if [ "$(date +%s)" -ge "$limite" ]; then echo "Tiempo agotado: $desc" >&2; "${compose[@]}" logs --tail 40 >&2; exit 1; fi
        sleep 2
    done
    echo "listo: $desc"
}

if [ ! -f .env ]; then
    cat > .env <<EOF
POSTGRES_DB=bankdoit
POSTGRES_USER=bankdoit
POSTGRES_PASSWORD=$(aleatoria)
REPLICADOR_PASSWORD=$(aleatoria)
BANKDOIT_API_PASSWORD=$(aleatoria)
BANKDOIT_MONITOR_PASSWORD=$(aleatoria)
BANKDOIT_CLAVE_CIFRADO=$(aleatoria)$(aleatoria)
BANKDOIT_CLAVE_SEUDONIMO=$(aleatoria)$(aleatoria)
BANKDOIT_ANALITICA_PASSWORD=$(aleatoria)
GRAFANA_ADMIN_PASSWORD=$(aleatoria)
EOF
    echo ".env de CI generado con contraseñas aleatorias"
fi

docker run --rm -v "$PWD/certs:/certs" postgres:16.4 bash /certs/generar.sh
chmod -R a+rwX respaldos 2>/dev/null || true      # el archivado de WAL escribe como postgres

"${compose[@]}" down -v --remove-orphans > /dev/null 2>&1 || true
"${compose[@]}" up -d nodo-a-primario-impar nodo-b-primario-par
init_completo() { docker logs "$1" 2>&1 | grep -q 'init process complete' && docker exec "$1" pg_isready -q -U bankdoit; }
esperar "inicialización de $A" 180 init_completo "$A"
esperar "inicialización de $B" 180 init_completo "$B"

"${compose[@]}" up -d nodo-a-replica-par nodo-b-replica-impar
sync() { [ "$(q "$1" "SELECT sync_state FROM pg_stat_replication WHERE application_name = '$2'")" = "sync" ]; }
esperar "réplica síncrona de $A" 180 sync "$A" replica_impar
esperar "réplica síncrona de $B" 180 sync "$B" replica_par

docker exec "$A" psql -U bankdoit -d bankdoit -q -v ON_ERROR_STOP=1 -f /datos/catalogo.sql > /dev/null
docker exec "$B" bash /scripts/suscribir_catalogo.sh
catalogo() { [ "$(q "$B" 'SELECT count(*) FROM partido')" = "3" ]; }
esperar "catálogo copiado al fragmento par" 60 catalogo

docker exec "$A" psql -U bankdoit -d bankdoit -q -v ON_ERROR_STOP=1 -f /datos/usuarios_impar.sql > /dev/null
docker exec "$B" psql -U bankdoit -d bankdoit -q -v ON_ERROR_STOP=1 -f /datos/usuarios_par.sql > /dev/null

for c in "$A" "$B" "$BR" "$AR"; do
    docker exec "$c" bash /scripts/20_acceso_api.sh | tail -1
done

echo "--- estado"
for c in "$A" "$B"; do
    echo "$c: $(q "$c" "SELECT string_agg(application_name || '=' || sync_state, ', ') FROM pg_stat_replication WHERE application_name LIKE 'replica%'")"
done
echo "cuentas con clave cifrada: $(q "$A" "SELECT count(*) FILTER (WHERE clave_cifrada) FROM cuenta") de $(q "$A" "SELECT count(*) FROM cuenta")"
echo ">>> Entorno distribuido listo (proyecto $PROYECTO)"
