# Evidencia: MongoDB alimentado desde PostgreSQL con seudonimización (#62)

Generado por `analytics/probar_extraccion.ps1` el 2026-11-28 12:15 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`) y un MongoDB de ensayo. Sin contraseñas ni llaves.

Primeras filas de la extracción (ya seudonimizadas):

| apuesta_id | usuario_id (seudónimo) | partido | deporte | monto | cuota | estado | origen |
| ---: | --- | ---: | --- | ---: | ---: | --- | --- |
| 1 | `u_1e4fe790b410c034504d` | 101 | Fútbol | 100.00 | 2.00 | pendiente | App A |
| 2 | `u_43e9fd8f632656acb71c` | 101 | Fútbol | 200.00 | 3.10 | pendiente |  |
| 3 | `u_1e4fe790b410c034504d` | 202 | Fútbol americano | 50.00 | 1.80 | ganada | App B |
| 4 | `u_bc6c228a38f7f57ea629` | 101 | Fútbol | 100.00 | 2.00 | pendiente |  |
| 5 | `u_1e4fe790b410c034504d` | 42 | Fútbol | 20.00 | 2.50 | pendiente |  |
| 6 | `u_43e9fd8f632656acb71c` | 202 | Fútbol americano | 7.00 | 2.20 | pendiente | App B |

## Comprobaciones

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Permisos | Ejecuta la extracción en ensayo-nodo-a-primario-impar | 9 apuestas | ✔ |
| Permisos | Ejecuta la extracción en ensayo-nodo-b-primario-par | 2 apuestas | ✔ |
| Permisos | No puede leer la tabla usuario (alias) | ERROR:  permission denied for table usuario | ✔ |
| Permisos | No puede leer el directorio de cuentas | ERROR:  permission denied for table cuenta | ✔ |
| Permisos | No puede registrar apuestas | ERROR:  permission denied for function registrar_apuesta | ✔ |
| Permisos | No puede calcular seudónimos por su cuenta | ERROR:  permission denied for function seudonimo | ✔ |
| Permisos | Solo se conecta con TLS desde su subred | hostssl 172.29.0.0 scram-sha-256; host all reject | ✔ |
| Extracción | extraer_postgres.py publica el corte | bankdoit_analytics.resumenes: fc87fbf5946913327da12cd1d09e58c3c51f6235329b6a0c2da433d89745a107 | ✔ |
| Extracción | Trae todas las apuestas de los dos fragmentos | 11 de 11 | ✔ |
| Extracción | Sin columnas de alias, fotos ni saldos | apuesta_id, usuario_id, partido_id, clave_operacion, deporte, equipo_local, equipo_visitante, fecha_partido, seleccion, monto, cuota, estado, origen, registrada_en, resuelta_en | ✔ |
| Seudonimización | Ningún alias aparece en la extracción | 0 de 7 alias encontrados | ✔ |
| Seudonimización | usuario_id reemplazado por un seudónimo | ejemplo: u_1e4fe790b410c034504d | ✔ |
| Seudonimización | Seudónimo estable: todas las apuestas del usuario 3 comparten el suyo | 8 apuestas con u_1e4fe790b410c034504d | ✔ |
| Seudonimización | Sin la llave del servidor no se calculan seudónimos | llave_de_seudonimo_no_configurada | ✔ |
| MongoDB | Corte con origen postgresql y todas las apuestas válidas | validas 11, fragmentos impar=9 par=2 | ✔ |
| MongoDB | Repetir sin cambios conserva el mismo corte | 1 corte(s) de PostgreSQL | ✔ |
| MongoDB | La apuesta nueva confirmada aparece en el siguiente corte | validas 11 -> 12 | ✔ |
| MongoDB | El último corte (el que lee /resultados/globales) viene de PostgreSQL | postgresql | ✔ |
| Seudonimización | El mismo usuario conserva su seudónimo entre cortes | u_43e9fd8f632656acb71c | ✔ |
| CSV | Las filas de deportes fuera del catálogo se descartan y se cuentan | 33142 descartadas (Baloncesto); quedan 66458 válidas de Fútbol y Fútbol americano | ✔ |
