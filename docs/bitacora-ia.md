# BANKDOIT · Bitácora de IA y decisiones de diseño

Esta bitácora registra el apoyo de IA, las verificaciones realizadas por el equipo y los cambios que respaldan las decisiones técnicas del proyecto.

## Aportaciones de Luis Fernando Barragán Medina

| Aportación | Apoyo de ChatGPT | Verificación realizada | Trazabilidad |
| --- | --- | --- | --- |
| Movimientos y presupuesto en PostgreSQL | Apoyo en la preparación del cambio y en el diagnóstico de la prueba local, incluido un error de autenticación y diferencias de codificación en la salida. | La prueba de integración seleccionada devolvió `1 passed`. También comprobé el flujo de registro en la aplicación. | [PR #118](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/118) |
| Recuerdos fotográficos | Apoyo para revisar la validación de imágenes y preparar las comprobaciones de acceso y persistencia. | Adjunté una foto, comprobé que el titular pudiera recuperarla (`200`) y que otra cuenta recibiera `404`. También comprobé que un segundo contenedor pudiera leer un archivo escrito en el volumen de ensayo. | [PR #119](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/119) |
| Cobertura y evidencia de Programación Python | Apoyo para interpretar el reporte de cobertura, identificar módulos con líneas sin cubrir y organizar la evidencia de la rúbrica. | El reporte inicial registró `76.10%` y superó el umbral de `60%`. La prueba adicional de estadísticas globales reportó `4 passed`. El ensayo con el CSV sintético leyó 1,000 filas y conservó 665 válidas. | [PR #120](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/120) · [PR #121](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/121) · [Evidencia de Python](programacion-python.md) |

## Decisiones de diseño y trazabilidad

| Decisión | Justificación | Implementación y evidencia |
| --- | --- | --- |
| Fragmentar por `usuario_id` | La API usa la paridad del identificador para dirigir cada operación al primario correspondiente. Las apuestas, el saldo y los movimientos de una misma cuenta quedan en el mismo fragmento y pueden actualizarse en una transacción local. | [Diseño de distribución](distribucion-datos.md) · [PR #48](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/48) |
| Priorizar la consistencia del saldo durante una partición de red | Para las escrituras del bankroll, el diseño adopta una postura CP. La confirmación espera a que la réplica aplique el cambio. Si se pierde la comunicación, la app permite guardar borradores. La promoción es manual y exige aislar primero al primario anterior para evitar dos primarios del mismo fragmento. | [PR #30](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/30) · [Evidencia en dos equipos](../database/distribuido/evidencia/evidencia_dos_equipos.md) |
| Distribuir un primario y una réplica cruzada por equipo | En la topología normal, la PC de escritorio (Nodo A) aloja el primario impar y la réplica par. La laptop (Nodo B) aloja el primario par y la réplica impar. Así, cada fragmento tiene una copia en otro equipo. La prueba física cubrió la caída del primario par, su promoción controlada y la resincronización. | [Guía de despliegue](despliegue.md) · [PR #72](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/72) |
| Restringir y cifrar el acceso a PostgreSQL | Tailscale y el firewall limitan los accesos de red. La API valida el certificado y el nombre del servidor con TLS `verify-full` y se conecta con un rol de permisos limitados. | [Guía de endurecimiento](seguridad/endurecimiento.md) · [PR #116](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/116) · [PR #117](https://github.com/BankDoIt-Equipo04/bank-do-it/pull/117) |