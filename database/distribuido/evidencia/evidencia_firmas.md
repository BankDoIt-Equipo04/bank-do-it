# Evidencia: firma digital de los respaldos (#76)

Generado por `database/distribuido/probar_firmas.ps1` el 2026-12-01 10:34 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`), respaldo `20261201-103315`.

**Esquema:** por cada respaldo se escribe una lista con el SHA-256 de sus archivos y se firma con una llave privada **Ed25519** (OpenSSL 3). `verificar_respaldos.ps1` comprueba la firma con la llave pública y recalcula cada SHA-256. La llave privada vive en `firmas\` (fuera de la carpeta de respaldos y del repositorio, legible solo por el usuario que respalda).

Lista firmada del respaldo lógico del fragmento impar:

```
d70f66d0d7c1c5760b74166f2065b3e5537ae9a28e09904261328bc1e6b913ca  logico/impar/bankdoit_impar_20261201-103315.dump
2746c365849812b5ced6671c4d9856a1865b48155e4ea1f8c79b0f72492c79ba  logico/impar/roles_impar_20261201-103315.sql
000081945c85cdb47528a7b3d045ad1e58f1b9752273b0167ce7a45ed2ef8421  manifiestos/impar_20261201-103315.json
```

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Llaves | Par de llaves Ed25519 en firmas\ | MCowBQYDK2VwAyEAZaY7SEnSCiZZsi9S04RphptqWildUx6yhel/rU5ddp8= | ✔ |
| Llaves | Algoritmo de la llave | ED25519 Public-Key: | ✔ |
| Respaldo | respaldar.ps1 firma el respaldo lógico y el físico de cada fragmento | impar_20261201-103315_logico.sig (3 archivos); impar_20261201-103315_fisico.sig (3 archivos); par_20261201-103315_logico.sig (3 archivos); par_20261201-103315_fisico.sig (3 archivos) | ✔ |
| Respaldo | La lista lógica cubre el dump, los roles y el manifiesto | logico/impar/bankdoit_impar_20261201-103315.dump, logico/impar/roles_impar_20261201-103315.sql, manifiestos/impar_20261201-103315.json | ✔ |
| Verificación | verificar_respaldos.ps1 acepta los 4 respaldos intactos | OK    impar_20261201-103315_fisico: firma válida, 3 archivos íntegros / OK    impar_20261201-103315_logico: firma válida, 3 archivos íntegros / OK    par_20261201-103315_fisico: firma válida, 3 archivos íntegros / OK    par_20261201-103315_logico: firma válida, 3 archivos íntegros | ✔ |
| Ataques | Un byte cambiado (posición 846396 de 1692791) en el dump | FALLO impar_20261201-103315_logico: modificado: logico/impar/bankdoit_impar_20261201-103315.dump  | ✔ |
| Ataques | Cambiar el dump y corregir su SHA-256 en la lista | FALLO impar_20261201-103315_logico: firma inválida: la lista fue alterada o se firmó con otra llave  | ✔ |
| Ataques | Lista corregida y firmada con la llave de un atacante | FALLO impar_20261201-103315_logico: firma inválida: la lista fue alterada o se firmó con otra llave  | ✔ |
| Ataques | Con la pública del atacante "pasaría": por eso la pública se toma de un lugar confiable, no de junto al respaldo | OK    impar_20261201-103315_logico: firma válida, 3 archivos íntegros | ✔ |
| Ataques | Firma borrada | FALLO impar_20261201-103315_logico: falta la firma (.sig)  | ✔ |
| Ataques | Archivo del respaldo eliminado | FALLO impar_20261201-103315_logico: falta logico/impar/roles_impar_20261201-103315.sql  | ✔ |
| Ataques | Al restaurar los originales vuelve a verificar | OK    impar_20261201-103315_fisico: firma válida, 3 archivos íntegros / OK    impar_20261201-103315_logico: firma válida, 3 archivos íntegros / OK    par_20261201-103315_fisico: firma válida, 3 archivos íntegros / OK    par_20261201-103315_logico: firma válida, 3 archivos íntegros | ✔ |
| Retención | Se eliminan las firmas de respaldos que la retención ya borró | 1 lista(s) huérfana(s) eliminada(s) | ✔ |
| Llave privada | No hay llaves privadas dentro de la carpeta de respaldos | 0 archivos .key | ✔ |
| Llave privada | Git ignora la carpeta firmas\ (la llave nunca se sube) | firmas/respaldos_firma.key ignorada | ✔ |
| Llave privada | Solo el usuario que respalda puede leer la llave privada | OSVALDO_SERNA\Osval | ✔ |
