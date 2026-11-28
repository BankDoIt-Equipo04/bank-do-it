#!/usr/bin/env bash
# BANKDOIT · ci/entorno_ci.sh  (#63)
# Exporta las variables con las que la API y el cliente de verificación
# se conectan a los dos primarios (uso: source ci/entorno_ci.sh).
DIR_DISTRIBUIDO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BANKDOIT_PG_PASSWORD="$(grep '^BANKDOIT_API_PASSWORD=' "$DIR_DISTRIBUIDO/.env" | cut -d= -f2-)"
CA="$DIR_DISTRIBUIDO/certs/ca.crt"
export BANKDOIT_PG_PASSWORD
export BANKDOIT_PG_IMPAR_DSN="host=localhost hostaddr=127.0.0.1 port=${PUERTO_A_PRIMARIO:-5441} dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=$CA"
export BANKDOIT_PG_PAR_DSN="host=localhost hostaddr=127.0.0.1 port=${PUERTO_B_PRIMARIO:-5451} dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=$CA"
export BANKDOIT_CA_NO_CONFIABLE="$DIR_DISTRIBUIDO/certs/ca_no_confiable.crt"
