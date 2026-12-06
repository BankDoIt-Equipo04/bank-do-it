# Registro de decisiones de diseño

Lineamientos del Proyecto Integrador, apartado 5.3. Cada decisión registra el contexto, las alternativas consideradas, la decisión tomada y su justificación con datos del propio sistema. La implementación y las evidencias se enlazan en cada caso. La bitácora de IA está en [bitacora-ia.md](bitacora-ia.md).

| # | Decisión | Estado | Responsables |
| --- | --- | --- | --- |
| D1 | Fragmentación horizontal por la paridad de `usuario_id` | Vigente | Equipo (propuesta) · implementó Osvaldo |
| D2 | Postura CP: replicación síncrona con `remote_apply` | Vigente | Equipo (propuesta) · implementó Osvaldo |
| D3 | Un primario y una réplica cruzada por equipo, con promoción manual | Vigente | Equipo · implementó Osvaldo |
| D4 | Catálogo compartido por replicación lógica desde el primario impar | Vigente | Osvaldo |
| D5 | TLS 1.3 obligatorio dentro de una VPN (Tailscale) | Vigente | Osvaldo y Luis |
| D6 | Respaldos firmados con Ed25519 y copia fuera del equipo | Vigente | Osvaldo |
| D7 | Administración remota solo por un bastión SSH con llaves | Vigente | Osvaldo |
| D8 | Seudonimización con HMAC para los datos de análisis | Vigente | Osvaldo |

---

## D1. Fragmentación horizontal por la paridad de `usuario_id`

**Contexto.** Las operaciones frecuentes empiezan siempre por la cuenta: consultar el historial, el saldo y el presupuesto, y reservar el monto de una apuesta. Reservar exige leer el saldo, insertar la apuesta y su movimiento, y actualizar el bankroll en **una sola transacción**.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Sin fragmentar (una base completa replicada) | No demuestra fragmentación y concentra todas las escrituras en un equipo |
| Fragmentación vertical (catálogo en un nodo y apuestas en otro) | La reserva tocaría dos nodos y necesitaría una transacción distribuida |
| Por rangos de `usuario_id` | Los usuarios nuevos caerían siempre en el último rango y desbalancearían la carga |
| Por *hash* del alias | Equivalente en balance, pero obliga a calcular el hash en cada capa; la paridad es directa y se puede verificar a simple vista |

**Decisión.** Fragmento impar y fragmento par según `usuario_id % 2`. Toda la información de una cuenta (usuario, bankroll, apuestas, movimientos y fotos) vive en su fragmento. Un directorio (`cuenta`) asocia el alias con el `usuario_id`, y la API elige la conexión por la paridad.

**Justificación con datos.**
- Con la carga sintética quedaron **33,297 apuestas impares y 33,161 pares** (diferencia del 0.4 %), sin descuadres en ningún fragmento.
- Cada reserva se resuelve en un solo primario.
- Restricción `ck_usuario_fragmento` en cada fragmento: un fragmento rechaza usuarios de la otra paridad (probado en `levantar_y_probar.ps1`).

**Evidencia.** [distribucion-datos.md](distribucion-datos.md) · [evidencia_carga_sintetica.md](../database/distribuido/evidencia/evidencia_carga_sintetica.md) · PR #19, #28, #74

## D2. Postura CP: replicación síncrona con `remote_apply`

**Contexto.** El saldo es dinero simulado, pero sus reglas son las de un banco: una apuesta confirmada no se puede perder ni cobrar dos veces. Los dos equipos se comunican por internet doméstico, que puede cortarse.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Replicación asíncrona (AP) | Si cae el primario justo después de confirmar, la apuesta se pierde en la réplica promovida |
| `synchronous_commit = on` | La réplica recibe el WAL, pero lo que acaba de confirmarse podría no verse todavía al leer en ella |
| Escritura en ambos nodos (multi-primario) | Conflictos de saldo entre nodos; PostgreSQL no lo soporta de forma nativa |

**Decisión.** Cada primario exige una réplica síncrona en el otro equipo con `synchronous_commit = remote_apply`: el `COMMIT` termina solo cuando la réplica ya aplicó el cambio. Durante una partición, las escrituras **esperan** en lugar de confirmarse sin copia, y la app guarda borradores con su clave de idempotencia. **Consistencia fuerte** para el bankroll y **eventual** para el catálogo (D4) y los cortes de MongoDB.

**Justificación con datos.**
- **Costo medido entre los equipos reales:** medianas de escritura de **153.6 ms** (impar) y **179.7 ms** (par), contra lecturas locales de unos 100 ms.
- **Prueba física (31 de 31):** durante la partición la escritura quedó en espera, y se confirmó al reconectar sin duplicarse.

**Evidencia.** [evidencia_dos_equipos.md](../database/distribuido/evidencia/evidencia_dos_equipos.md) · [evidencia_fallas.md](../database/distribuido/evidencia/evidencia_fallas.md) · PR #30, #72

## D3. Un primario y una réplica cruzada por equipo, con promoción manual

**Contexto.** Solo hay dos computadoras (la PC y la laptop de Luis) y deben sobrevivir a la caída de cualquiera de ellas.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Ambos primarios en la PC y ambas réplicas en la laptop | Si cae la PC no queda ningún primario y se detienen todas las escrituras |
| Conmutación automática (Patroni con etcd) | Con dos nodos no hay quórum: una partición haría que ambos lados se promovieran (*split brain*). Se necesita un tercer equipo |

**Decisión.** La PC aloja el primario impar y la réplica par; la laptop, el primario par y la réplica impar. La promoción es **manual y controlada**: primero se aísla el primario anterior (`docker update --restart=no`) y después se promueve la réplica con `pg_promote()`. El equipo recuperado vuelve como réplica síncrona del nuevo primario.

**Justificación con datos.** En la prueba física se cayó el primario par: su réplica en la PC siguió respondiendo lecturas, se promovió y no confirmó escrituras hasta tener réplica. Al reconstruir la laptop como réplica, la escritura en espera se confirmó una sola vez.

**Evidencia.** [evidencia_dos_equipos.md](../database/distribuido/evidencia/evidencia_dos_equipos.md) · [GUIA_PRUEBAS_DOS_EQUIPOS.md](../database/distribuido/GUIA_PRUEBAS_DOS_EQUIPOS.md) · PR #71, #72

## D4. Catálogo compartido por replicación lógica desde el primario impar

**Contexto.** Deportes, equipos y partidos los consultan todas las cuentas, y las apuestas de ambos fragmentos los referencian con llave foránea.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Duplicarlo a mano en cada fragmento | Se desincroniza |
| Un tercer nodo solo para el catálogo | No hay tercer equipo |
| Consultas remotas (`postgres_fdw`) | Cada apuesta dependería del otro nodo y se pierde la llave foránea local |

**Decisión.** El primario impar es dueño del catálogo y lo publica (`PUBLICATION catalogo`). El fragmento par se suscribe y tiene triggers que impiden editarlo localmente. Es consistencia **eventual**, aceptable porque un partido nuevo puede tardar segundos en aparecer sin afectar ningún saldo.

**Justificación con datos.** En la carga sintética, los 800 partidos llegaron al fragmento par por la suscripción antes de cargar sus apuestas, y el script lo verifica.

**Evidencia.** `database/distribuido/init/10_fragmento.sh` · [evidencia_carga_sintetica.md](../database/distribuido/evidencia/evidencia_carga_sintetica.md) · PR #28, #74

## D5. TLS 1.3 obligatorio dentro de una VPN (Tailscale)

**Contexto.** Los nodos se comunican por internet y la app se publica en la web.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Solo VPN, sin TLS | Cualquier equipo dentro de la VPN podría leer el tráfico |
| TLS opcional (`sslmode=prefer`) | La captura de tráfico mostró que el administrador y el replicador **podían conectarse en claro** |
| Permitir TLS 1.2 | nmap encontró **30 cifrados** sin secreto perfecto hacia adelante o en modo CBC |

**Decisión.**
- **Red:** Tailscale con ACL por etiqueta (`tag:nodo`), donde solo se permiten los puertos de PostgreSQL y HTTPS.
- **PostgreSQL:** `hostssl` para todos los roles por red y `ssl_min_protocol_version = TLSv1.3`.
- **Clientes:** la API valida el nombre del servidor y la CA (`verify-full`); las réplicas, la CA (`verify-ca`).
- **App:** HTTPS con el certificado de Tailscale.

**Justificación con datos.**
- **Captura antes y después:** la consulta del administrador dejó de verse en claro.
- **nmap después:** solo TLS 1.3 y calificación A.
- **Equipos reales:** los puertos 5441, 5442, 5451 y 5452 conectan; el 445 y el 3389 quedan bloqueados por la ACL.

**Evidencia.** [evidencia_trafico.md](../database/distribuido/evidencia/evidencia_trafico.md) · [evaluacion_vulnerabilidades.md](seguridad/evaluacion_vulnerabilidades.md) · [evidencia_endurecimiento.md](../database/distribuido/evidencia/evidencia_endurecimiento.md) · PR #81, #108, #111, #117

## D6. Respaldos firmados con Ed25519 y copia fuera del equipo

**Contexto.** Un respaldo alterado podría restaurar saldos falsos, y un respaldo que vive en el mismo disco se pierde junto con él.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| Solo el SHA-256 en el manifiesto | Quien altere el respaldo también puede reescribir el manifiesto |
| GPG o RSA | Funcionan, pero son más pesados de administrar; Ed25519 viene en OpenSSL 3 sin dependencias extra |
| Copia solo en el mismo equipo | No protege de la pérdida del disco |

**Decisión.**
- **Firma:** cada respaldo genera una lista SHA-256 firmada con una llave privada Ed25519. Antes de restaurar se verifica con la pública.
- **Rotación:** al rotar la llave, la pública anterior se archiva.
- **Copia externa:** en una USB o en otro equipo (regla 3-2-1).

**Justificación con datos.**
- Se detectaron un byte cambiado, una lista corregida por un atacante y una firma de otra llave.
- Se recuperaron los dos fragmentos desde una USB.
- Tras rotar la llave, el respaldo anterior siguió verificándose y restaurándose.

**Evidencia.** [evidencia_firmas.md](../database/distribuido/evidencia/evidencia_firmas.md) · [evidencia_custodia.md](../database/distribuido/evidencia/evidencia_custodia.md) · [custodia_respaldos.md](seguridad/custodia_respaldos.md) · PR #80, #115

## D7. Administración remota solo por un bastión SSH con llaves

**Contexto.** Los nodos necesitan administración remota, y abrir SSH en cada contenedor multiplica la superficie de ataque.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| SSH en cada nodo | Más puertos expuestos y más configuraciones que mantener |
| SSH con contraseña | Vulnerable a fuerza bruta |
| Solo `docker exec` local | No permite administración remota |

**Decisión.**
- **Única puerta:** un bastión con SSH solo por llaves Ed25519, sin root ni reenvíos.
- **Firewall:** iptables con política `DROP`, y fail2ban.
- **Detección:** Suricata vigila la red de los nodos.
- **Nodos:** no tienen servidor SSH y corren con privilegios mínimos.

**Justificación con datos.**
- 25 de 25 comprobaciones.
- Se rechazaron la contraseña, root y una llave ajena.
- fail2ban bloqueó tras 4 intentos.
- Suricata generó las cuatro alertas provocadas y ninguna con la administración legítima.

**Evidencia.** [endurecimiento.md](seguridad/endurecimiento.md) · [evidencia_endurecimiento.md](../database/distribuido/evidencia/evidencia_endurecimiento.md) · PR #116

## D8. Seudonimización con HMAC para los datos de análisis

**Contexto.** MongoDB guarda datos para análisis por deporte y partido. No necesita saber quién apostó, pero sí agrupar las apuestas de una misma persona.

**Alternativas.**

| Alternativa | Por qué no |
| --- | --- |
| SHA-256 sin llave | Con identificadores pequeños (1001, 1002…) se revierte probando todos los valores |
| Cifrado reversible | Quien tenga la llave recupera al usuario, y el análisis no lo necesita |
| Solo agregados | Se pierde la posibilidad de analizar por persona |

**Decisión.** HMAC-SHA256 con una llave que vive fuera de la base, aplicado al usuario y a la clave de operación. Un rol de solo lectura (`bankdoit_analitica`) puede ejecutar únicamente la extracción, y en ella no van alias, fotos ni saldos.

**Justificación con datos.**
- Ningún alias apareció en la extracción, y cada usuario conservó el mismo seudónimo.
- Sin la llave, la función se niega a calcular seudónimos.
- El rol de análisis no puede leer la tabla de usuarios.

**Evidencia.** [evidencia_analitica.md](../database/distribuido/evidencia/evidencia_analitica.md) · PR #70
