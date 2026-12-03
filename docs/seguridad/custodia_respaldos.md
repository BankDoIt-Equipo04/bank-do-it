# Custodia de respaldos y rotación de secretos

Seguridad en Sistemas de Cómputo I y Bases de Datos (#100). Responsable: Osvaldo Yair Serna Salazar. Complementa el [análisis de riesgos](analisis_riesgos.md) (riesgos R9, R10 y R11).

## 1. Dónde viven los respaldos (regla 3-2-1)

| Copia | Lugar | Quién | Frecuencia | Herramienta |
| --- | --- | --- | --- | --- |
| 1. Original | `database\distribuido\respaldos\` de cada nodo: lógico diario, físico y WAL para PITR | Luis | Diario (Programador de tareas) | `respaldar.ps1` (firma cada respaldo) |
| 2. Fuera del equipo | USB o disco externo, guardado aparte de las computadoras | Luis o Osvaldo | Semanal y antes de cada entrega | `copiar_respaldos.ps1 -Destino E:\BANKDOIT` |
| 3. Otro equipo | Carpeta del otro nodo o del equipo de Osvaldo, por Tailscale | Equipo | Semanal | `copiar_respaldos.ps1 -Destino \\equipo\carpeta` |

Reglas:
- **La copia es acumulativa:** lo que la retención borra en el origen (7 diarios, 4 semanales y 2 físicos) se conserva en el destino, así hay respaldos más antiguos recuperables.
- **La copia nunca lleva llaves privadas ni el `.env`.** Solo lleva los respaldos, sus listas firmadas y las llaves públicas.
- **Antes de restaurar** se verifica la firma con la llave pública confiable. `restaurar_copia.ps1` lo hace solo y se niega a restaurar si algo no cuadra.
- **Prueba de recuperación:** una vez al mes, Osvaldo recupera el respaldo más reciente desde la copia externa con `restaurar_copia.ps1` y guarda el resultado.

## 2. Inventario de secretos y rotación prevista

| Secreto | Dónde | Custodia | Cuándo se rota | Cómo | Efecto en los respaldos anteriores |
| --- | --- | --- | --- | --- | --- |
| Contraseñas de `bankdoit_api`, `replicador` y `bankdoit_monitor` | `.env` de cada nodo y `backend\.env` | Luis | Antes de cada entrega y si se sospecha una filtración | `rotar_contrasenas.ps1 -Rol api\|replicador\|monitor` (sin detener el servicio; en dos equipos con la misma `-NuevaClave`) | **Ninguno.** Los roles se respaldan sin contraseñas (`--no-role-passwords`), así que un respaldo viejo se restaura con las contraseñas vigentes |
| Contraseñas de `bankdoit_analitica` y del administrador | `.env` de cada nodo | Luis | Igual que las anteriores | `ALTER ROLE ... PASSWORD` en cada primario y actualizar `.env` | Ninguno, por la misma razón |
| `BANKDOIT_CLAVE_CIFRADO` (cifrado de las claves derivadas) | `.env` de cada nodo y gestor de contraseñas | Luis y Osvaldo | Solo si se filtra | Volver a cifrar `cuenta` con la llave nueva dentro de una transacción (descifrar con la anterior y cifrar con la nueva) y actualizar `.env` | **Los respaldos anteriores necesitan la llave ANTERIOR** para que sus cuentas inicien sesión. Por eso cada versión de la llave se conserva en el gestor mientras existan respaldos cifrados con ella |
| `BANKDOIT_CLAVE_SEUDONIMO` (seudonimización para MongoDB) | `.env` de cada nodo | Luis | Al cerrar un periodo de análisis | Cambiar en `.env` y recrear los contenedores | Los cortes ya publicados siguen legibles, pero sus seudónimos no se pueden comparar con los nuevos |
| Llave de firma de respaldos | `database\distribuido\firmas\` del equipo que respalda | Quien respalda | Antes de cada entrega o si se compromete | `generar_llaves_firma.ps1 -Forzar`: la pública anterior se archiva en `firmas\anteriores\` | **Siguen verificándose** con la pública archivada (probado). Sin el archivo, ya no se podrían verificar |
| CA del proyecto (`ca.key`) | Solo en el equipo que la generó, fuera de los nodos | Quien la generó | Al vencer (noviembre de 2027) o si se filtra | Generar CA nueva, volver a emitir los certificados de nodos y API y repartir `ca.crt` | Ninguno: los respaldos no dependen de los certificados |
| Certificados TLS de nodos y API | `certs\` | Luis | Una vez al año | Borrar el `.crt` y correr `generar_certificados.ps1` | Ninguno |

**Lección del #105:** después de rotar una contraseña, primero se recrean los contenedores (`docker compose --profile ... up -d`) y después se corre `20_acceso_api.sh`. En otro orden, ese script vuelve a aplicar la contraseña que el contenedor guardó al crearse.

**Rotación antes de la entrega final:**
1. Rotar las contraseñas de los cinco roles.
2. Rotar la llave de firma.
3. Hacer un respaldo nuevo y una copia externa.
4. Comprobar con `verificar_respaldos.ps1` que los respaldos anteriores siguen verificándose.
5. Compartir los secretos nuevos solo en persona o con un gestor de contraseñas.

## 3. Hallazgo: carpetas sincronizadas con la nube

En la computadora de Osvaldo, el repositorio está dentro de una carpeta que **OneDrive sincroniza con la nube**. Con eso también se suben el `.env`, `certs\ca.key`, la llave privada de firma y los respaldos. Ahí solo hay secretos de la simulación, pero en un nodo real sería una copia no controlada de todos los secretos.

**Medida:** en los equipos de los nodos, clonar el repositorio fuera de carpetas sincronizadas (por ejemplo `C:\BANKDOIT`) y guardar la copia externa solo en el destino definido arriba.

## 4. Verificación

`probar_custodia.ps1` hace todo el ciclo:
1. respaldo firmado
2. copia al destino y verificación ahí mismo
3. recuperación de los dos fragmentos desde la copia, en un PostgreSQL aislado, comparando con el manifiesto
4. rotación de la llave de firma
5. comprobación de que el respaldo anterior sigue verificándose y recuperándose
6. rechazo de una copia alterada
7. comprobación de que sin la llave archivada el respaldo anterior ya no se puede verificar

```powershell
cd database\distribuido
.\probar_custodia.ps1 -Destino E:\BANKDOIT     # con la USB o el disco externo conectado
```

Resultados en [evidencia_custodia.md](../../database/distribuido/evidencia/evidencia_custodia.md) (copia en un dispositivo externo) y [evidencia_custodia_ensayo.md](../../database/distribuido/evidencia/evidencia_custodia_ensayo.md) (ensayo en el mismo equipo).
