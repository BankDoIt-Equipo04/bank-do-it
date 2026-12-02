# Evidencia: generador reproducible de datos sintéticos (#96)

Ejecutado el 2026-12-02 en la computadora de Osvaldo con `analytics/generar_datos.py` (Python 3, solo biblioteca estándar) sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`), recién desplegada.

## 1. Reproducibilidad

| Ejecución | Comando | SHA-256 del archivo |
| --- | --- | --- |
| 1 | `generar_datos.py` (semilla 2026) | `9c82b4bd4dc0be4f910c859871ad852c4730c373b7f050b38b15a7eaaf618e46` |
| 2 | `generar_datos.py` (semilla 2026, otra vez) | `9c82b4bd4dc0be4f910c859871ad852c4730c373b7f050b38b15a7eaaf618e46` |
| 3 | `generar_datos.py --semilla 7` | `bdc62db41bcf5bf9c0b00c3cc293233d2aef06c87d268622b1b5e44319952b75` |
| 4 | `generar_datos.py` en la carga a PostgreSQL | `9c82b4bd4dc0be4f910c859871ad852c4730c373b7f050b38b15a7eaaf618e46` |

La misma semilla produce el mismo archivo byte por byte; otra semilla produce otro. Generar las 100,000 filas toma unos 5 segundos.

## 2. Procesamiento con `procesar.py` (pandas)

`procesar.py --solo-validar --csv datos/BANKDOIT_apuestas_generado.csv`:

| Concepto | Generado | CSV original (referencia) |
| --- | --- | --- |
| Filas leídas | 100,000 | 100,000 |
| Duplicadas exactas | 200 | 200 |
| Montos inválidos | 100 | 100 |
| Estados inválidos | 100 | 100 |
| Fuera del catálogo (Baloncesto) | 33,106 | 33,142 |
| Fechas inválidas | 0 | 0 |
| **Válidas** | **66,494** | 66,458 |

Las proporciones de errores coinciden con las del CSV original, así que la limpieza descarta lo mismo.

## 3. Carga en los fragmentos con `cargar_postgres.py`

`cargar_postgres.py --csv datos/BANKDOIT_apuestas_generado.csv`, con TLS `verify-full` hacia los dos primarios:

| Fragmento | Usuarios | Apuestas | Movimientos | Descuadres | Tamaño antes → después | Tiempo |
| --- | --- | --- | --- | --- | --- | --- |
| impar (Nodo A) | 500 | 33,309 | 66,753 | 0 | 8.8 MB → 35.3 MB | 24.8 s |
| par (Nodo B) | 500 | 33,185 | 66,552 | 0 | 8.4 MB → 35.0 MB | 24.2 s |

Catálogo: 801 partidos (los de Fútbol y Fútbol americano), sin partidos incoherentes. Total: 200,299 filas (usuarios + apuestas + movimientos) en 52.3 s.

Comprobación en las cuatro instancias (`conciliar_bankroll()`):

| Instancia | Apuestas sintéticas | Descuadres |
| --- | --- | --- |
| nodo-a-primario-impar | 33,309 | 0 |
| nodo-b-replica-impar | 33,309 | 0 |
| nodo-b-primario-par | 33,185 | 0 |
| nodo-a-replica-par | 33,185 | 0 |

Cada réplica tiene exactamente lo mismo que su primario y los saldos cuadran.
