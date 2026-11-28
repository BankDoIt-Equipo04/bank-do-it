#!/bin/bash
# =====================================================================
# BANKDOIT · tls.sh  (#32)
# Envoltura del arranque: copia el certificado y la llave del nodo desde
# /certs-origen (montado de solo lectura, fuera del repositorio) a una
# carpeta propia con los permisos que exige PostgreSQL (llave 0600 del
# usuario postgres) y después ejecuta el comando original.
# TLS_NODO = nodo-a | nodo-b (qué certificado usa este contenedor).
# =====================================================================
set -euo pipefail
ORIGEN=/certs-origen
DESTINO=/var/lib/postgresql/tls

if [ ! -f "$ORIGEN/$TLS_NODO.crt" ] || [ ! -f "$ORIGEN/$TLS_NODO.key" ]; then
    echo "Faltan $ORIGEN/$TLS_NODO.crt y .key. Ejecuta .\\generar_certificados.ps1" >&2
    exit 1
fi
mkdir -p "$DESTINO"
cp "$ORIGEN/$TLS_NODO.crt" "$DESTINO/server.crt"
cp "$ORIGEN/$TLS_NODO.key" "$DESTINO/server.key"
cp "$ORIGEN/ca.crt" "$DESTINO/ca.crt"
chmod 600 "$DESTINO/server.key"
chmod 644 "$DESTINO/server.crt" "$DESTINO/ca.crt"
if [ "$(id -u)" = "0" ]; then
    chown -R postgres:postgres "$DESTINO"
fi
# Llave del cifrado en reposo (#63): se pasa al servidor como parámetro al
# arrancar, así no queda escrita en el directorio de datos ni en respaldos.
if [ -n "${BANKDOIT_CLAVE_CIFRADO:-}" ] && [ "${1:-}" = "docker-entrypoint.sh" ]; then
    set -- "$@" -c "bankdoit.clave_cifrado=$BANKDOIT_CLAVE_CIFRADO"
fi
# Llave de la seudonimización para el análisis (#62), igual que la anterior.
if [ -n "${BANKDOIT_CLAVE_SEUDONIMO:-}" ] && [ "${1:-}" = "docker-entrypoint.sh" ]; then
    set -- "$@" -c "bankdoit.clave_seudonimo=$BANKDOIT_CLAVE_SEUDONIMO"
fi
exec "$@"
