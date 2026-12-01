# Guía: pruebas entre los dos equipos (#61)

Responsable: Osvaldo Yair Serna Salazar. Apoyo en los equipos: Luis Fernando Barragán Medina.

Las pruebas se ejecutan **desde la computadora de Osvaldo** con `cliente/probar_dos_equipos.py`, que se conecta por Tailscale y TLS (`verify-full`) a las cuatro instancias desplegadas en el #60:

| Nodo | Equipo | IP de Tailscale | Puertos |
| --- | --- | --- | --- |
| A | PC de escritorio de Luis | `100.99.43.35` | 5441 primario impar · 5442 réplica par |
| B | Laptop de Luis | `100.108.222.106` | 5451 primario par · 5452 réplica impar |

Duración aproximada: 15 minutos. Se recomienda hacerlo en llamada con pantalla compartida.

## 1. Preparación (una sola vez)

**Osvaldo**
1. Instalar Tailscale en su computadora e iniciar sesión.
2. Guardar fuera del repositorio (por ejemplo en `C:\Users\Osval\BANKDOIT_nodos\`) el `.env` del Nodo A y `ca.crt` que envió Luis. No copiar `.key` ni `ca.key`; no subirlos a GitHub.
3. Comprobar que ve a los dos equipos: `tailscale ping 100.99.43.35` y `tailscale ping 100.108.222.106`.

**Luis**
1. Dar acceso a Osvaldo en su red de Tailscale (invitarlo a la tailnet o compartirle los dos equipos desde la consola de Tailscale).
2. Agregar la IP de Tailscale de Osvaldo a `RED_CIDR` en el `.env` de **ambos** equipos (separada por espacio) y aplicarlo:
   ```powershell
   docker compose --profile nodo-a up -d        # en la PC   (recrea con la nueva variable; los datos se conservan)
   docker compose --profile nodo-b up -d        # en la laptop
   docker exec <contenedor> bash /scripts/20_acceso_api.sh   # en los 4 contenedores, primero los primarios
   ```
3. Si se aplicó la regla del Firewall de Windows limitada a la subred, incluir también la IP de Osvaldo.

## 2. Prueba rápida de conexión

Desde `database\distribuido` en la computadora de Osvaldo (solo fases 1 a 3, sin fallas):

```powershell
.\cliente\.venv\Scripts\python.exe .\cliente\probar_dos_equipos.py --env C:\Users\Osval\BANKDOIT_nodos\nodo-a.env --ca C:\Users\Osval\BANKDOIT_nodos\ca.crt --ip-a 100.99.43.35 --ip-b 100.108.222.106 --solo-distribucion
```

Si falla la conexión: revisar Tailscale, el firewall y que la IP de Osvaldo esté en `RED_CIDR`.

## 3. Prueba completa

El mismo comando **sin** `--solo-distribucion`. El script se detiene y pide cada acción; Luis la hace y Osvaldo presiona Enter:

| Momento | Luis hace (en la laptop, Nodo B) | El script comprueba |
| --- | --- | --- |
| 4. Partición | Desconectar Tailscale (`tailscale down` o salir de la app) | La escritura en el Nodo A queda **en espera** (CP) y la lectura sigue funcionando |
| 4. Reconexión | Volver a conectar Tailscale (`tailscale up`) | La escritura se confirma y llega a la réplica del Nodo B |
| 5. Caída | `docker kill nodo-b-primario-par` | El primario par no responde; la réplica par del Nodo A sigue leyendo |
| 5. Aislar | `docker update --restart=no nodo-b-primario-par` (no volver a encenderlo) | Osvaldo promueve la réplica par del Nodo A; las escrituras esperan réplica |
| 5. Resincronizar | Desde `database\distribuido`:<br>`$env:PAR_NUEVO_PRIMARIO_HOST='100.99.43.35'; $env:PAR_NUEVO_PRIMARIO_PUERTO='5442'`<br>`docker compose --profile recuperacion up -d nodo-b-replica-par` | El equipo recuperado queda como réplica síncrona y la escritura en espera se confirma |

Al terminar se genera `evidencia/evidencia_dos_equipos.md` con la ubicación de cada cuenta, la **latencia de la replicación síncrona entre equipos** y todas las comprobaciones. Osvaldo la sube en un PR que cierra el #61.

## 4. Después de la prueba: volver a la configuración original

Tras la fase 5 el primario par queda en el Nodo A. Para la presentación conviene regresar a la topología original. Como los datos son de prueba, lo más simple es que Luis repita el despliegue del #60 en ambos equipos (`docker compose --profile ... --profile recuperacion down -v` y volver a levantar en orden). La alternativa sin borrar datos es repetir la misma promoción controlada en sentido contrario (*failback*).

## Ensayo local

El mismo script se puede ensayar en una sola computadora contra la simulación (`--simulacion <prefijo>`): el propio script ejecuta con Docker las acciones de Luis. Así se probó antes de usarlo en los equipos reales.
