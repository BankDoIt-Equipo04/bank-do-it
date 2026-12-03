# Evidencia: custodia de respaldos y rotación de la llave de firma (#100)

Generado por `database/distribuido/probar_custodia.ps1` el 2026-12-02 19:19, proyecto `bankdoit-ensayo`, equipo de origen `OSVALDO_SERNA`.

Destino de la copia: `D:\BANKDOIT` (fuera del equipo de origen).

Respaldos: `20261202-191507` (llave `16232e8e65aa087b`) y `20261202-191803` (llave `071fce660ef1a28f`, después de rotar). Plan de custodia y rotación: [docs/seguridad/custodia_respaldos.md](../../../docs/seguridad/custodia_respaldos.md).

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Respaldo | Respaldo firmado con la llave actual | 20261202-191507 · llave 16232e8e65aa087b | ✔ |
| Copia | Copia al destino y firmas verificadas ya en el destino | Copiados 96 archivos nuevos o cambiados a D:\BANKDOIT\respaldos (8 respaldos firmados en total). >>> Copia verificada: los 8 respaldos tienen firma válida en el destino. | ✔ |
| Copia | La copia no contiene llaves privadas ni el .env | 0 archivos sensibles | ✔ |
| Recuperación | Respaldo impar 20261202-191507 recuperado desde la copia | firma válida (llave actual), 3 archivos íntegros · usuarios 7 · apuestas 8 · movimientos 17 · partidos 5 (= manifiesto) · 0 descuadres | ✔ |
| Recuperación | Respaldo par 20261202-191507 recuperado desde la copia | firma válida (llave actual), 3 archivos íntegros · usuarios 6 · apuestas 4 · movimientos 10 · partidos 5 (= manifiesto) · 0 descuadres | ✔ |
| Rotación | Llave nueva y la pública anterior archivada en firmas\anteriores | 16232e8e65aa087b -> 071fce660ef1a28f · 2 archivada(s) | ✔ |
| Rotación | El respaldo anterior a la rotación sigue verificándose (llave archivada) | OK    impar_20261202-191507_logico: firma válida (llave anterior (respaldos_firma_20261202-191758.pub)), 3 archivos íntegros | ✔ |
| Rotación | El respaldo nuevo se firma y verifica con la llave nueva | OK    impar_20261202-191803_logico: firma válida (llave actual), 3 archivos íntegros | ✔ |
| Rotación | El respaldo anterior sigue recuperándose después de rotar | firma válida (llave anterior (respaldos_firma_20261202-191758.pub)), 3 archivos íntegros · 0 descuadres | ✔ |
| Controles | Una copia alterada se rechaza antes de restaurar | RECHAZADO: modificado: logico/par/bankdoit_par_20261202-191507.dump | ✔ |
| Controles | Sin la llave archivada, los respaldos anteriores ya no se pueden verificar | FALLO impar_20261202-191507_fisico: firma inválida: la lista fue alterada o se firmó con una llave no confiable | ✔ |
