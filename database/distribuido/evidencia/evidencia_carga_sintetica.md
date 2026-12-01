# Evidencia: carga de los datos sintéticos en PostgreSQL (#73)

Generado por `analytics/probar_carga.ps1` el 2026-12-01 09:51 sobre la instalación distribuida (proyecto `bankdoit-ensayo`).

## Limpieza del CSV (mismas reglas que `procesar.py`)

| Concepto | Filas |
| --- | --- |
| leidas | 100000 |
| duplicadas_exactas | 200 |
| claves_en_conflicto | 0 |
| montos_invalidos | 100 |
| cuotas_invalidas | 0 |
| estados_invalidos | 100 |
| deportes_fuera_de_catalogo | 33142 |
| fechas_invalidas | 0 |
| validas | 66458 |
| partidos_incoherentes | 0 |
| apuestas_de_partidos_incoherentes | 0 |

## Resultado por fragmento

| Fragmento | Usuarios | Apuestas | Movimientos | Descuadres | Tamaño antes | Tamaño después | Tiempo |
| --- | --- | --- | --- | --- | --- | --- | --- |
| impar | 500 | 33297 | 66800 | 0 | 8.8 MB | 35.4 MB | 24.3 s |
| par | 500 | 33161 | 66567 | 0 | 8.4 MB | 34.8 MB | 24.0 s |

Total: 200825 filas sintéticas (usuarios + apuestas + movimientos), 800 partidos en el catálogo. Cada fragmento se escribe en una transacción, confirmada por su réplica síncrona en el otro nodo.

## Comprobaciones

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Carga | cargar_postgres.py termina sin errores | 50.4 s | ✔ |
| Limpieza | Filas leídas del CSV | 100000 | ✔ |
| Limpieza | Filas válidas tras la limpieza de procesar.py | 66458 (duplicadas 200, montos 100, estados 100, fuera de catálogo 33142) | ✔ |
| Distribución | Fragmento impar: usuarios y apuestas completos | 500 usuarios · 33297 apuestas · 66800 movimientos | ✔ |
| Distribución | Fragmento impar: ningún usuario de la otra paridad | 0 | ✔ |
| Distribución | Fragmento par: usuarios y apuestas completos | 500 usuarios · 33161 apuestas · 66567 movimientos | ✔ |
| Distribución | Fragmento par: ningún usuario de la otra paridad | 0 | ✔ |
| Réplicas | La réplica impar (Nodo B) es igual a su primario | 500/33297/66800 · 5997628.70 | ✔ |
| Réplicas | La réplica par (Nodo A) es igual a su primario | 500/33161/66567 · 5992912.76 | ✔ |
| Catálogo | Los partidos sintéticos llegaron al fragmento par por la suscripción | 800 de 800 | ✔ |
| Volumen | Filas sintéticas en PostgreSQL (usuarios + apuestas + movimientos) | 200825 | ✔ |
| Integridad | ensayo-nodo-a-primario-impar: bankroll = movimientos = apuestas pendientes | descuadres 0 de 503 | ✔ |
| Integridad | ensayo-nodo-b-replica-impar: bankroll = movimientos = apuestas pendientes | descuadres 0 de 503 | ✔ |
| Integridad | ensayo-nodo-b-primario-par: bankroll = movimientos = apuestas pendientes | descuadres 0 de 503 | ✔ |
| Integridad | ensayo-nodo-a-replica-par: bankroll = movimientos = apuestas pendientes | descuadres 0 de 503 | ✔ |
| Integridad | ensayo-nodo-a-primario-impar: ningún saldo negativo | 0 | ✔ |
| Integridad | ensayo-nodo-a-primario-impar: cada apuesta tiene su reserva y, si se resolvió, su liquidación | 0 sin movimientos | ✔ |
| Integridad | ensayo-nodo-b-primario-par: ningún saldo negativo | 0 | ✔ |
| Integridad | ensayo-nodo-b-primario-par: cada apuesta tiene su reserva y, si se resolvió, su liquidación | 0 sin movimientos | ✔ |
| Repetición | La segunda carga no duplica nada | 2 fragmentos omitidos; impar 500/33297/66800 · 5997628.70; par 500/33161/66567 · 5992912.76 | ✔ |
| Acceso | No están en el directorio de cuentas (no pueden iniciar sesión) | 0 cuentas | ✔ |
| Acceso | Las cuentas reales usan otro rango de identificadores | primera cuenta 1001 · sintéticos desde 900001 | ✔ |
| Almacenamiento | Fragmento impar crece con la carga | 8.8 MB -> 35.4 MB | ✔ |
| Almacenamiento | Fragmento par crece con la carga | 8.4 MB -> 34.8 MB | ✔ |
| Almacenamiento | Prometheus expone el tamaño de las 4 instancias | nodo-a-primario-impar=35.4 MB; nodo-a-replica-par=34.8 MB; nodo-b-primario-par=34.8 MB; nodo-b-replica-impar=35.4 MB | ✔ |
| Almacenamiento | Prometheus expone las filas por tabla en los primarios | apuesta par=33163; apuesta impar=33301; movimiento par=66572; movimiento impar=66809 | ✔ |

## Panel de Grafana

El tablero **BANKDOIT · PostgreSQL distribuido** incluye tres paneles nuevos: *Crecimiento del almacenamiento por instancia* (`bankdoit_nodo_tamano_bytes`), *Tamaño por tabla en los primarios* (`bankdoit_tabla_bytes`) y *Filas por tabla en los primarios* (`bankdoit_tabla_filas`). Al correr la carga con el perfil `monitoreo` encendido se ve el salto de tamaño en las cuatro instancias.
