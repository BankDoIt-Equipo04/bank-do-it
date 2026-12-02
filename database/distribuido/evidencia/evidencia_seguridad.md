# Evidencia: seguridad de la base de datos (#63)

Generado por `database/distribuido/probar_seguridad.ps1` el 2026-12-02 10:39 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`). No incluye contraseñas ni llaves.

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Cifrado | pgcrypto instalado en el primario impar | pgcrypto | ✔ |
| Cifrado | El servidor recibió la llave (parámetro, no tabla) | bankdoit.clave_cifrado configurada | ✔ |
| Cifrado | Cuentas existentes cifradas al aplicar la configuración | 2 de 2 | ✔ |
| Cifrado | La tabla guarda la clave cifrada, no la original | original 1c9395741bff745f… / guardada c30d0409030209a7… (98 bytes) | ✔ |
| Cifrado | buscar_cuenta devuelve la clave original a la API | 1c9395741bff745f… (igual) | ✔ |
| Cifrado | pg_dump no contiene ni la clave derivada ni la llave | no aparecen | ✔ |
| Cifrado | Sin la llave (p. ej. un respaldo restaurado en otro servidor) no se descifra | llave_de_cifrado_no_configurada | ✔ |
| Cifrado | La réplica guarda la cuenta igual de cifrada | cifrada en nodo-b-replica-impar | ✔ |
| Rotación | La conexión abierta antes de rotar sigue funcionando | consulta ok (4 partidos) | ✔ |
| Rotación | Una conexión nueva con la contraseña vieja se rechaza | rechazada: password authentication failed | ✔ |
| Rotación | Una conexión nueva con la contraseña nueva entra | bankdoit_api | ✔ |
| Rotación | .env actualizado con la nueva contraseña | BANKDOIT_API_PASSWORD | ✔ |
| Rotación | Las réplicas reconectan con la nueva contraseña (incluso tras reiniciarlas) | replica_impar y replica_par en sync | ✔ |
| Rotación | Una escritura se confirma y se replica después de rotar | apuesta 9 en la réplica | ✔ |
| Rotación | La suscripción del catálogo sigue copiando con la nueva contraseña | 5 partidos en ambos primarios | ✔ |
| pg_hba | ensayo-nodo-a-primario-impar sin reglas abiertas a cualquier dirección | 0 reglas abiertas | ✔ |
| pg_hba | ensayo-nodo-b-primario-par sin reglas abiertas a cualquier dirección | 0 reglas abiertas | ✔ |
| pg_hba | ensayo-nodo-b-replica-impar sin reglas abiertas a cualquier dirección | 0 reglas abiertas | ✔ |
| pg_hba | ensayo-nodo-a-replica-par sin reglas abiertas a cualquier dirección | 0 reglas abiertas | ✔ |
| pg_hba | bankdoit_api solo entra con TLS desde su subred; lo demás se rechaza | hostssl 172.29.0.0 scram-sha-256; host all reject | ✔ |
| pg_hba | trust solo por el socket local del contenedor | 0 reglas trust por red | ✔ |
| Roles | Un solo superusuario (administración) | bankdoit | ✔ |
| Roles | Roles separados: API, monitor y replicación | bankdoit_api=sin replicación, bankdoit_monitor=sin replicación, replicador=replicación | ✔ |
| Parámetros | ensayo-nodo-a-primario-impar TLS y SCRAM | on / TLSv1.3 / scram-sha-256 | ✔ |
| Parámetros | ensayo-nodo-b-primario-par TLS y SCRAM | on / TLSv1.3 / scram-sha-256 | ✔ |
| Parámetros | ensayo-nodo-b-replica-impar TLS y SCRAM | on / TLSv1.3 / scram-sha-256 | ✔ |
| Parámetros | ensayo-nodo-a-replica-par TLS y SCRAM | on / TLSv1.3 / scram-sha-256 | ✔ |
| Secretos | Ninguna contraseña ni llave del .env en archivos versionados | 0 encontradas en 8 revisadas | ✔ |
| Secretos | .env, llaves y respaldos ignorados por Git | 4 de 4 | ✔ |

`pg_hba.conf` del primario impar:

```
local   all          all                              trust
local   replication  all                              trust
host    all          all              127.0.0.1       scram-sha-256
hostssl bankdoit     bankdoit_api     172.29.0.0      scram-sha-256
hostssl bankdoit     bankdoit_analitic172.29.0.0      scram-sha-256
host    all          bankdoit_api     all             reject
host    all          bankdoit_analiticall             reject
hostssl replication  replicador       172.29.0.0      scram-sha-256
hostssl bankdoit     replicador       172.29.0.0      scram-sha-256
hostssl all          bankdoit         172.29.0.0      scram-sha-256
hostssl bankdoit     bankdoit_monitor 172.29.0.0      scram-sha-256
hostnossall          all              all             reject
```
