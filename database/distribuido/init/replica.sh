#!/bin/bash
# =====================================================================
# BANKDOIT · replica.sh  (#17)
# Arranque de una RÉPLICA física. La primera vez copia el primario con
# pg_basebackup y la deja en modo standby (solo lectura); después solo
# arranca PostgreSQL y sigue recibiendo el WAL del primario.
# Variables: PRIMARIO_HOST, PRIMARIO_PUERTO, REPLICA_NOMBRE,
#            REPLICADOR_PASSWORD.
# =====================================================================
set -euo pipefail
PGDATA="${PGDATA:-/var/lib/postgresql/data}"
# Con la CA disponible, la réplica exige TLS y valida que el primario tenga
# un certificado de nuestra CA (#77). Sin ella, libpq usa "prefer".
SSL_CONN=""
if [ -f /var/lib/postgresql/tls/ca.crt ]; then
    export PGSSLMODE=verify-ca PGSSLROOTCERT=/var/lib/postgresql/tls/ca.crt
    SSL_CONN=" sslmode=verify-ca sslrootcert=/var/lib/postgresql/tls/ca.crt"
fi

if [ ! -s "$PGDATA/PG_VERSION" ]; then
    echo "[$REPLICA_NOMBRE] Esperando al primario $PRIMARIO_HOST:$PRIMARIO_PUERTO..."
    # El primario debe haber terminado su inicialización (ranura creada).
    until PGPASSWORD="$REPLICADOR_PASSWORD" psql -h "$PRIMARIO_HOST" -p "$PRIMARIO_PUERTO" \
            -U replicador -d "${POSTGRES_DB:-bankdoit}" -tAc \
            "SELECT 1 FROM pg_replication_slots WHERE slot_name = '$REPLICA_NOMBRE'" 2>/dev/null \
          | grep -q 1; do
        sleep 2
    done

    echo "[$REPLICA_NOMBRE] Copiando el primario con pg_basebackup..."
    PGPASSWORD="$REPLICADOR_PASSWORD" pg_basebackup \
        -h "$PRIMARIO_HOST" -p "$PRIMARIO_PUERTO" -U replicador \
        -D "$PGDATA" -X stream -S "$REPLICA_NOMBRE" -c fast -P

    # Conexión al primario y ranura; standby.signal = arrancar como réplica.
    cat >> "$PGDATA/postgresql.auto.conf" <<EOF
primary_conninfo = 'host=$PRIMARIO_HOST port=$PRIMARIO_PUERTO user=replicador password=$REPLICADOR_PASSWORD application_name=$REPLICA_NOMBRE$SSL_CONN'
primary_slot_name = '$REPLICA_NOMBRE'
EOF
    touch "$PGDATA/standby.signal"
    chmod 700 "$PGDATA"
    echo "[$REPLICA_NOMBRE] Copia lista."
fi

# cluster_name también es el application_name con el que el primario
# reconoce a esta réplica como síncrona.
# TLS para las conexiones de clientes (tls.sh deja el certificado listo).
TLS=()
if [ -f /var/lib/postgresql/tls/server.crt ]; then
    TLS=(-c ssl=on -c ssl_cert_file=/var/lib/postgresql/tls/server.crt
         -c ssl_key_file=/var/lib/postgresql/tls/server.key -c ssl_min_protocol_version=TLSv1.2)
fi
# Si la réplica se promueve (#18), archiva el WAL de su fragmento (#57).
ARCHIVO=()
if [ -n "${FRAGMENTO_RESPALDO:-}" ]; then
    destino="/respaldos/wal/$FRAGMENTO_RESPALDO"
    ARCHIVO=(-c archive_mode=on -c archive_timeout=60s
             -c "archive_command=mkdir -p $destino && test ! -f $destino/%f && cp %p $destino/%f")
fi
# Llave del cifrado en reposo (#63), por si la réplica se promueve.
LLAVE=()
if [ -n "${BANKDOIT_CLAVE_CIFRADO:-}" ]; then LLAVE=(-c "bankdoit.clave_cifrado=$BANKDOIT_CLAVE_CIFRADO"); fi
if [ -n "${BANKDOIT_CLAVE_SEUDONIMO:-}" ]; then LLAVE+=(-c "bankdoit.clave_seudonimo=$BANKDOIT_CLAVE_SEUDONIMO"); fi
exec postgres -c hot_standby=on -c cluster_name="$REPLICA_NOMBRE" -c wal_receiver_timeout=10s "${TLS[@]}" "${ARCHIVO[@]}" "${LLAVE[@]}"
