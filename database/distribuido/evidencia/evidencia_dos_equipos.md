# Evidencia: pruebas entre los dos equipos (#61)

Generado por `database/distribuido/cliente/probar_dos_equipos.py` el 2026-11-30 22:17 desde la computadora de Osvaldo por Tailscale.

- Nodo A (PC de Luis): `100.99.43.35` · primario impar :5441 · réplica par :5442
- Nodo B (laptop de Luis): `100.108.222.106` · primario par :5451 · réplica impar :5452
- Conexiones de administración con TLS `verify-full`. Sin contraseñas ni llaves.

## Dónde quedó cada cuenta

| Cuenta | Fragmento | Primario | Réplica | Usuario/bankroll/apuestas/movimientos · saldo |
| --- | --- | --- | --- | --- |
| 1003 | impar | `nodo-a-primario-impar` | `nodo-b-replica-impar` | 1/1/1/2 · 900.00 / 100.00 |
| 1004 | par | `nodo-b-primario-par` | `nodo-a-replica-par` | 1/1/1/2 · 900.00 / 100.00 |

## Latencia

| Primario | Escritura con réplica síncrona en el otro equipo | Lectura local |
| --- | --- | --- |
| `nodo-a-primario-impar` | media 157.8 ms · mediana 153.6 ms · p95 215.3 ms | media 116.6 ms · mediana 102.4 ms · p95 205.2 ms |
| `nodo-b-primario-par` | media 196.9 ms · mediana 179.7 ms · p95 309.0 ms | media 158.3 ms · mediana 154.4 ms · p95 209.1 ms |

## Bitácora

```

== 1. Estado de las cuatro instancias ==

== 2. Distribución con una cuenta impar y una par ==

== 3. Latencia (20 operaciones por tipo) ==
  nodo-a-primario-impar: escritura con réplica síncrona en el otro equipo → media 157.8 ms · mediana 153.6 ms · p95 215.3 ms
  nodo-a-primario-impar: lectura local → media 116.6 ms · mediana 102.4 ms · p95 205.2 ms
  nodo-b-primario-par: escritura con réplica síncrona en el otro equipo → media 196.9 ms · mediana 179.7 ms · p95 309.0 ms
  nodo-b-primario-par: lectura local → media 158.3 ms · mediana 154.4 ms · p95 209.1 ms

== 4. Partición de red ==
  ACCIÓN: En la laptop (Nodo B): desconectar Tailscale (tailscale down o salir de la app).
  ACCIÓN: En la laptop (Nodo B): volver a conectar Tailscale (tailscale up).

== 5. Caída del primario par, promoción y resincronización ==
  ACCIÓN: En la laptop (Nodo B): apagar de golpe el primario par → docker kill nodo-b-primario-par
  ACCIÓN: En la laptop (Nodo B): aislar el primario anterior → docker update --restart=no nodo-b-primario-par (y no volver a encenderlo como primario)
  ACCIÓN: En la laptop (Nodo B), desde database/distribuido: reconstruir el equipo como réplica del nuevo primario →
      $env:PAR_NUEVO_PRIMARIO_HOST='100.99.43.35'; $env:PAR_NUEVO_PRIMARIO_PUERTO='5442'
      docker compose --profile recuperacion up -d nodo-b-replica-par
```

## Comprobaciones

| Fase | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Estado | nodo-a-primario-impar (100.99.43.35:5441) | primario, fragmento impar, TLS TLSv1.3 | ✔ |
| Estado | nodo-a-replica-par (100.99.43.35:5442) | réplica, fragmento par, TLS TLSv1.3 | ✔ |
| Estado | nodo-b-primario-par (100.108.222.106:5451) | primario, fragmento par, TLS TLSv1.3 | ✔ |
| Estado | nodo-b-replica-impar (100.108.222.106:5452) | réplica, fragmento impar, TLS TLSv1.3 | ✔ |
| Estado | nodo-a-primario-impar → replica_impar en el otro equipo | ('streaming', 'sync', '172.28.0.1/32') | ✔ |
| Estado | nodo-b-primario-par → replica_par en el otro equipo | ('streaming', 'sync', '172.28.0.1/32') | ✔ |
| Distribución | Dos cuentas seguidas en el directorio (Nodo A) | [1003, 1004] | ✔ |
| Distribución | Cuenta 1003: reenvío con la misma clave | apuesta 47, reenvío=True | ✔ |
| Distribución | Cuenta 1003 (impar) en su primario nodo-a-primario-impar | 1/1/1/2 · 900.00 / 100.00 | ✔ |
| Distribución | Cuenta 1003 replicada en nodo-b-replica-impar (el otro equipo) | 1/1/1/2 · 900.00 / 100.00 | ✔ |
| Distribución | Cuenta 1003 ausente en nodo-b-primario-par | 0/0/0/0 · — | ✔ |
| Distribución | Cuenta 1003 ausente en nodo-a-replica-par | 0/0/0/0 · — | ✔ |
| Distribución | Cuenta 1004: reenvío con la misma clave | apuesta 46, reenvío=True | ✔ |
| Distribución | Cuenta 1004 (par) en su primario nodo-b-primario-par | 1/1/1/2 · 900.00 / 100.00 | ✔ |
| Distribución | Cuenta 1004 replicada en nodo-a-replica-par (el otro equipo) | 1/1/1/2 · 900.00 / 100.00 | ✔ |
| Distribución | Cuenta 1004 ausente en nodo-a-primario-impar | 0/0/0/0 · — | ✔ |
| Distribución | Cuenta 1004 ausente en nodo-b-replica-impar | 0/0/0/0 · — | ✔ |
| Distribución | Partido 101 igual en los dos equipos | [(101, 'América', 'Chivas')] | ✔ |
| Latencia | Las 20 escrituras de la cuenta 1003 ya están en nodo-b-replica-impar | 20 de 20 | ✔ |
| Latencia | Las 20 escrituras de la cuenta 1004 ya están en nodo-a-replica-par | 20 de 20 | ✔ |
| Partición | La escritura en el Nodo A queda en espera de su réplica (CP) | en espera=1, visible=0 | ✔ |
| Partición | Lectura en el Nodo A durante la partición | disponible 880.00 | ✔ |
| Partición | Al reconectar, la escritura en espera se confirma | apuesta 89 | ✔ |
| Partición | La escritura llegó a la réplica del Nodo B | 1 apuesta | ✔ |
| Caída | El primario par no responde | caído | ✔ |
| Caída | La réplica par (Nodo A) sigue respondiendo lecturas | disponible 880.00 | ✔ |
| Caída | Promover la réplica par del Nodo A (pg_promote) | ahora es primario del fragmento par | ✔ |
| Caída | El nuevo primario no confirma sin réplica (CP) | en espera=1 | ✔ |
| Caída | El equipo recuperado quedó como réplica síncrona del nuevo primario | replica_par en sync | ✔ |
| Caída | La escritura en espera se confirmó al resincronizar | apuesta 112 | ✔ |
| Caída | La apuesta está en la réplica recuperada (Nodo B) | 1 apuesta | ✔ |
