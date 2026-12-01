"""BANKDOIT · Pruebas entre los dos equipos reales (#61).

Se ejecuta desde la computadora de Osvaldo, conectada a la red de Tailscale, y se
conecta por TLS (verify-full) como administrador a las cuatro instancias:

    Nodo A (PC de Luis)     primario impar :5441 · réplica par   :5442
    Nodo B (laptop de Luis) primario par   :5451 · réplica impar :5452

Fases:
  1. Estado: rol, TLS y replicación síncrona de cada instancia.
  2. Distribución: una cuenta impar y una par; dónde quedan sus datos y su réplica.
  3. Latencia: escrituras con replicación síncrona entre equipos vs. lecturas.
  4. Partición de red (Luis desconecta Tailscale en la laptop).
  5. Caída del primario par, promoción de su réplica y resincronización.
Las acciones físicas (cortar la red, apagar un contenedor) las hace Luis cuando el
script lo pide. Con --simulacion las ejecuta el propio script con Docker sobre la
simulación local, para ensayar.

Ejemplo (desde database/distribuido):
  cliente\\.venv\\Scripts\\python.exe cliente\\probar_dos_equipos.py --env <ruta al .env del Nodo A>
      --ca <ruta a ca.crt> --ip-a 100.99.43.35 --ip-b 100.108.222.106
"""
from __future__ import annotations

import argparse
import hashlib
import re
import secrets
import statistics
import subprocess
import sys
import threading
import time
from datetime import datetime
from decimal import Decimal
from pathlib import Path

import psycopg
from psycopg import sql as _sql  # noqa: F401  (disponible para ampliaciones)

resultados: list[dict] = []
bitacora: list[str] = []
fallos = 0


# ------------------------------------------------------------------ utilidades
def anotar(texto: str) -> None:
    print(texto)
    bitacora.append(texto)


def verificar(fase: str, prueba: str, ok: bool, obtenido) -> None:
    global fallos
    resultados.append(dict(fase=fase, prueba=prueba, ok=bool(ok), obtenido=str(obtenido)))
    print(f"{'OK   ' if ok else 'FALLO'} [{fase}] {prueba}: {obtenido}")
    if not ok:
        fallos += 1


def leer_env(ruta: Path) -> dict:
    datos = {}
    for linea in ruta.read_text(encoding="utf-8-sig").splitlines():
        m = re.match(r"^\s*([A-Z_]+)=(.*)$", linea)
        if m:
            datos[m.group(1)] = m.group(2).strip()
    return datos


class Instancia:
    def __init__(self, nombre, host, ip, puerto, args):
        self.nombre, self.host, self.ip, self.puerto, self.args = nombre, host, ip, puerto, args

    def dsn(self):
        return (f"host={self.host} hostaddr={self.ip} port={self.puerto} dbname={self.args.base} "
                f"user={self.args.usuario} sslmode=verify-full sslrootcert='{self.args.ca}'")

    def conectar(self, timeout=5):
        return psycopg.connect(self.dsn(), password=self.args.clave, autocommit=True, connect_timeout=timeout)

    def q(self, consulta, params=None):
        with self.conectar() as c:
            return c.execute(consulta, params).fetchall()

    def uno(self, consulta, params=None):
        filas = self.q(consulta, params)
        return filas[0][0] if filas else None

    def responde(self):
        try:
            self.uno("SELECT 1")
            return True
        except psycopg.Error:
            return False


def esperar(condicion, segundos, descripcion):
    limite = time.time() + segundos
    while time.time() < limite:
        try:
            if condicion():
                return True
        except psycopg.Error:
            pass
        time.sleep(2)
    print(f"  (tiempo agotado: {descripcion})")
    return False


def accion(args, instruccion_luis: str, simulada):
    """Pide a Luis una acción física o, en simulación, la ejecuta con Docker."""
    anotar(f"  ACCIÓN: {instruccion_luis}")
    if args.simulacion is not None:
        for comando in simulada:
            subprocess.run(comando, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        input("  Pídeselo a Luis y presiona Enter cuando confirme que ya lo hizo... ")


def apuesta_en_segundo_plano(instancia, usuario, clave, monto):
    """Lanza una escritura que puede quedar esperando a la réplica (como la app)."""
    estado = {"listo": False, "error": None, "apuesta": None}

    def correr():
        try:
            with instancia.conectar(timeout=10) as c:
                estado["apuesta"] = c.execute(
                    "SELECT apuesta_id FROM registrar_apuesta(%s, %s, 101, 'Local', %s, 2.00)",
                    (usuario, clave, monto)).fetchone()[0]
        except psycopg.Error as e:
            estado["error"] = str(e).splitlines()[0]
        estado["listo"] = True

    hilo = threading.Thread(target=correr, daemon=True)
    hilo.start()
    return estado, hilo


# ---------------------------------------------------------------------- fases
def fase_estado(I):
    anotar("\n== 1. Estado de las cuatro instancias ==")
    for clave, inst in I.items():
        try:
            fila = inst.q("SELECT pg_is_in_recovery(), (SELECT nombre FROM fragmento_local), "
                          "(SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()), "
                          "(SELECT version FROM pg_stat_ssl WHERE pid = pg_backend_pid())")[0]
            rol = "réplica" if fila[0] else "primario"
            esperado = "réplica" if "repl" in clave else "primario"
            verificar("Estado", f"{inst.nombre} ({inst.ip}:{inst.puerto})", rol == esperado and fila[2],
                      f"{rol}, fragmento {fila[1]}, TLS {fila[3]}")
        except psycopg.Error as e:
            verificar("Estado", f"{inst.nombre} ({inst.ip}:{inst.puerto})", False, str(e).splitlines()[0])
    for clave, replica in (("a_prim", "replica_impar"), ("b_prim", "replica_par")):
        try:
            r = I[clave].q("SELECT state, sync_state, client_addr::text FROM pg_stat_replication WHERE application_name = %s", (replica,))
        except psycopg.Error as e:
            sys.exit(f"No se puede consultar {I[clave].nombre}: {str(e).splitlines()[0]}")
        verificar("Estado", f"{I[clave].nombre} → {replica} en el otro equipo",
                  bool(r) and r[0][:2] == ("streaming", "sync"), r[0] if r else "sin réplica")


def crear_cuenta(I, alias):
    sal = secrets.token_bytes(16)
    clave = hashlib.pbkdf2_hmac("sha256", b"ClaveDePrueba123", sal, 1000)
    uid = I["a_prim"].uno("SELECT registrar_cuenta(%s, %s, %s)", (alias, sal, clave))
    destino = I["a_prim"] if uid % 2 else I["b_prim"]
    destino.uno("SELECT crear_usuario(%s, 'cuenta-en-directorio', 1000.00, NULL, 'usuario', %s)", (alias, uid))
    I["a_prim"].uno("SELECT activar_cuenta(%s)", (uid,))
    return uid


def ubicacion(inst, uid):
    return inst.uno(
        "SELECT (SELECT count(*) FROM usuario WHERE usuario_id = %(u)s) || '/' || "
        "(SELECT count(*) FROM bankroll WHERE usuario_id = %(u)s) || '/' || "
        "(SELECT count(*) FROM apuesta WHERE usuario_id = %(u)s) || '/' || "
        "(SELECT count(*) FROM movimiento WHERE usuario_id = %(u)s) || ' · ' || "
        "COALESCE((SELECT saldo_disponible || ' / ' || monto_en_juego FROM bankroll WHERE usuario_id = %(u)s), '—')",
        {"u": uid})


def fase_distribucion(I, sello):
    anotar("\n== 2. Distribución con una cuenta impar y una par ==")
    cuentas = [crear_cuenta(I, f"dos-equipos-{n}-{sello}") for n in (1, 2)]
    verificar("Distribución", "Dos cuentas seguidas en el directorio (Nodo A)",
              {u % 2 for u in cuentas} == {0, 1}, cuentas)
    tabla = []
    for uid in cuentas:
        frag = "impar" if uid % 2 else "par"
        prim, repl = (I["a_prim"], I["b_repl"]) if uid % 2 else (I["b_prim"], I["a_repl"])
        otros = [I["b_prim"], I["a_repl"]] if uid % 2 else [I["a_prim"], I["b_repl"]]
        clave = f"dos-equipos-{uid}-{sello}"
        r1 = prim.q("SELECT apuesta_id, es_reenvio FROM registrar_apuesta(%s, %s, 101, 'Local', 100.00, 2.00)", (uid, clave))[0]
        r2 = prim.q("SELECT apuesta_id, es_reenvio FROM registrar_apuesta(%s, %s, 101, 'Local', 100.00, 2.00)", (uid, clave))[0]
        verificar("Distribución", f"Cuenta {uid}: reenvío con la misma clave", r1[0] == r2[0] and r2[1], f"apuesta {r1[0]}, reenvío={r2[1]}")
        en_prim, en_repl = ubicacion(prim, uid), ubicacion(repl, uid)
        verificar("Distribución", f"Cuenta {uid} ({frag}) en su primario {prim.nombre}",
                  en_prim.startswith("1/1/1/2") and en_prim.endswith("900.00 / 100.00"), en_prim)
        verificar("Distribución", f"Cuenta {uid} replicada en {repl.nombre} (el otro equipo)", en_repl == en_prim, en_repl)
        for o in otros:
            verificar("Distribución", f"Cuenta {uid} ausente en {o.nombre}", ubicacion(o, uid).startswith("0/0/0/0"), ubicacion(o, uid))
        tabla.append((uid, frag, prim.nombre, repl.nombre, en_prim))
    partido = [I[k].q("SELECT p.partido_id, el.nombre, ev.nombre FROM partido p JOIN equipo el ON el.equipo_id = p.equipo_local_id "
                      "JOIN equipo ev ON ev.equipo_id = p.equipo_visitante_id WHERE p.partido_id = 101") for k in ("a_prim", "b_prim")]
    verificar("Distribución", "Partido 101 igual en los dos equipos", partido[0] == partido[1] and partido[0], partido[0])
    return cuentas, tabla


def medir(inst, consulta, params_por_iteracion):
    tiempos = []
    with inst.conectar() as c:
        for p in params_por_iteracion:
            t = time.perf_counter()
            c.execute(consulta, p).fetchall()
            tiempos.append((time.perf_counter() - t) * 1000)
    return tiempos


def resumen_ms(t):
    t = sorted(t)
    return f"media {statistics.mean(t):.1f} ms · mediana {statistics.median(t):.1f} ms · p95 {t[int(len(t) * 0.95) - 1]:.1f} ms"


def fase_latencia(I, cuentas, sello, n):
    anotar(f"\n== 3. Latencia ({n} operaciones por tipo) ==")
    lat = {}
    for uid in cuentas:
        prim = I["a_prim"] if uid % 2 else I["b_prim"]
        escrituras = medir(prim, "SELECT apuesta_id FROM registrar_apuesta(%s, %s, 202, 'Chiefs', 1.00, 2.00)",
                           [(uid, f"latencia-{uid}-{sello}-{i}") for i in range(n)])
        lecturas = medir(prim, "SELECT saldo_disponible FROM bankroll WHERE usuario_id = %s", [(uid,)] * n)
        lat[prim.nombre] = (escrituras, lecturas)
        anotar(f"  {prim.nombre}: escritura con réplica síncrona en el otro equipo → {resumen_ms(escrituras)}")
        anotar(f"  {prim.nombre}: lectura local → {resumen_ms(lecturas)}")
        repl = I["b_repl"] if uid % 2 else I["a_repl"]
        visibles = repl.uno("SELECT count(*) FROM apuesta WHERE usuario_id = %s AND clave_operacion LIKE %s", (uid, f"latencia-{uid}-{sello}-%"))
        verificar("Latencia", f"Las {n} escrituras de la cuenta {uid} ya están en {repl.nombre}", visibles == n, f"{visibles} de {n}")
    return lat


def fase_particion(I, args, cuentas, sello):
    anotar("\n== 4. Partición de red ==")
    uid = next(u for u in cuentas if u % 2)
    antes = I["a_prim"].uno("SELECT saldo_disponible FROM bankroll WHERE usuario_id = %s", (uid,))
    p = args.simulacion or ""
    accion(args, "En la laptop (Nodo B): desconectar Tailscale (tailscale down o salir de la app).",
           [["docker", "network", "disconnect", f"{args.red}", f"{p}nodo-b-primario-par"],
            ["docker", "network", "disconnect", f"{args.red}", f"{p}nodo-b-replica-impar"]])
    clave = f"particion-{sello}"
    estado, hilo = apuesta_en_segundo_plano(I["a_prim"], uid, clave, Decimal("3.00"))
    time.sleep(8)
    espera = I["a_prim"].uno("SELECT esperando_replica FROM estado_nodo()")
    visible = I["a_prim"].uno("SELECT count(*) FROM apuesta WHERE clave_operacion = %s", (clave,))
    verificar("Partición", "La escritura en el Nodo A queda en espera de su réplica (CP)",
              not estado["listo"] and espera >= 1 and visible == 0, f"en espera={espera}, visible={visible}")
    verificar("Partición", "Lectura en el Nodo A durante la partición",
              I["a_prim"].uno("SELECT saldo_disponible FROM bankroll WHERE usuario_id = %s", (uid,)) == antes, f"disponible {antes}")
    accion(args, "En la laptop (Nodo B): volver a conectar Tailscale (tailscale up).",
           [["docker", "network", "connect", "--alias", "nodo-b-primario-par", f"{args.red}", f"{p}nodo-b-primario-par"],
            ["docker", "network", "connect", "--alias", "nodo-b-replica-impar", f"{args.red}", f"{p}nodo-b-replica-impar"]])
    ok = esperar(lambda: estado["listo"], 180, "confirmación de la escritura")
    verificar("Partición", "Al reconectar, la escritura en espera se confirma", ok and not estado["error"], estado["error"] or f"apuesta {estado['apuesta']}")
    esperar(lambda: I["b_repl"].responde(), 120, "réplica impar accesible")
    esperar(lambda: I["b_repl"].uno("SELECT count(*) FROM apuesta WHERE clave_operacion = %s", (clave,)) == 1, 60, "réplica al día")
    verificar("Partición", "La escritura llegó a la réplica del Nodo B",
              I["b_repl"].uno("SELECT count(*) FROM apuesta WHERE clave_operacion = %s", (clave,)) == 1, "1 apuesta")
    hilo.join(1)


def fase_caida(I, args, cuentas, sello):
    anotar("\n== 5. Caída del primario par, promoción y resincronización ==")
    uid = next(u for u in cuentas if not u % 2)
    p = args.simulacion or ""
    antes = I["a_repl"].uno("SELECT saldo_disponible FROM bankroll WHERE usuario_id = %s", (uid,))
    accion(args, "En la laptop (Nodo B): apagar de golpe el primario par → docker kill nodo-b-primario-par",
           [["docker", "kill", f"{p}nodo-b-primario-par"]])
    esperar(lambda: not I["b_prim"].responde(), 60, "primario par caído")
    verificar("Caída", "El primario par no responde", not I["b_prim"].responde(), "caído")
    verificar("Caída", "La réplica par (Nodo A) sigue respondiendo lecturas",
              I["a_repl"].uno("SELECT saldo_disponible FROM bankroll WHERE usuario_id = %s", (uid,)) == antes, f"disponible {antes}")
    accion(args, "En la laptop (Nodo B): aislar el primario anterior → docker update --restart=no nodo-b-primario-par "
                 "(y no volver a encenderlo como primario)",
           [["docker", "update", "--restart=no", f"{p}nodo-b-primario-par"],
            ["docker", "network", "disconnect", f"{args.red}", f"{p}nodo-b-primario-par"]])
    promovida = I["a_repl"].uno("SELECT pg_promote(true, 60)")
    verificar("Caída", "Promover la réplica par del Nodo A (pg_promote)",
              promovida and not I["a_repl"].uno("SELECT pg_is_in_recovery()"), "ahora es primario del fragmento par")
    clave = f"promovido-{sello}"
    estado, hilo = apuesta_en_segundo_plano(I["a_repl"], uid, clave, Decimal("5.00"))
    time.sleep(6)
    verificar("Caída", "El nuevo primario no confirma sin réplica (CP)", not estado["listo"],
              f"en espera={I['a_repl'].uno('SELECT esperando_replica FROM estado_nodo()')}")
    I["a_repl"].uno("SELECT pg_create_physical_replication_slot('replica_par') WHERE NOT EXISTS "
                    "(SELECT 1 FROM pg_replication_slots WHERE slot_name = 'replica_par')")
    accion(args, f"En la laptop (Nodo B), desde database/distribuido: reconstruir el equipo como réplica del nuevo primario →\n"
                 f"      $env:PAR_NUEVO_PRIMARIO_HOST='{I['a_repl'].ip}'; $env:PAR_NUEVO_PRIMARIO_PUERTO='{I['a_repl'].puerto}'\n"
                 f"      docker compose --profile recuperacion up -d nodo-b-replica-par",
           [["docker", "compose", "-p", args.proyecto_sim, "--profile", "recuperacion", "up", "-d", "nodo-b-replica-par"]])
    ok = esperar(lambda: I["a_repl"].uno("SELECT sync_state FROM pg_stat_replication WHERE application_name = 'replica_par'") == "sync", 300, "réplica reconstruida")
    verificar("Caída", "El equipo recuperado quedó como réplica síncrona del nuevo primario", ok, "replica_par en sync")
    I["a_repl"].uno("SELECT txid_current()")
    esperar(lambda: estado["listo"], 120, "escritura en espera")
    verificar("Caída", "La escritura en espera se confirmó al resincronizar", estado["listo"] and not estado["error"],
              estado["error"] or f"apuesta {estado['apuesta']}")
    nueva_replica = Instancia("nodo-b-replica-par (recuperada)", I["b_prim"].host, I["b_prim"].ip, I["b_prim"].puerto, args)
    esperar(lambda: nueva_replica.uno("SELECT count(*) FROM apuesta WHERE clave_operacion = %s", (clave,)) == 1, 60, "réplica recuperada al día")
    verificar("Caída", "La apuesta está en la réplica recuperada (Nodo B)",
              nueva_replica.uno("SELECT count(*) FROM apuesta WHERE clave_operacion = %s", (clave,)) == 1, "1 apuesta")
    hilo.join(1)


# ----------------------------------------------------------------- evidencia
def evidencia(ruta: Path, args, tabla, lat):
    md = ["# Evidencia: pruebas entre los dos equipos (#61)", "",
          f"Generado por `database/distribuido/cliente/probar_dos_equipos.py` el {datetime.now():%Y-%m-%d %H:%M} "
          f"{'en simulación local' if args.simulacion is not None else 'desde la computadora de Osvaldo por Tailscale'}.",
          "", f"- Nodo A (PC de Luis): `{args.ip_a}` · primario impar :{args.puerto_a_prim} · réplica par :{args.puerto_a_repl}",
          f"- Nodo B (laptop de Luis): `{args.ip_b}` · primario par :{args.puerto_b_prim} · réplica impar :{args.puerto_b_repl}",
          "- Conexiones de administración con TLS `verify-full`. Sin contraseñas ni llaves.", "",
          "## Dónde quedó cada cuenta", "", "| Cuenta | Fragmento | Primario | Réplica | Usuario/bankroll/apuestas/movimientos · saldo |",
          "| --- | --- | --- | --- | --- |"]
    md += [f"| {u} | {f} | `{p}` | `{r}` | {d} |" for u, f, p, r, d in tabla]
    if lat:
        md += ["", "## Latencia", "", "| Primario | Escritura con réplica síncrona en el otro equipo | Lectura local |", "| --- | --- | --- |"]
        md += [f"| `{k}` | {resumen_ms(e)} | {resumen_ms(l)} |" for k, (e, l) in lat.items()]
    md += ["", "## Bitácora", "", "```"] + bitacora + ["```", "", "## Comprobaciones", "", "| Fase | Prueba | Obtenido | |", "| --- | --- | --- | --- |"]
    md += [f"| {r['fase']} | {r['prueba']} | {r['obtenido'].replace('|', '/')} | {'✔' if r['ok'] else '✘'} |" for r in resultados]
    ruta.write_text("\n".join(md) + "\n", encoding="utf-8")
    print(f"\nEvidencia guardada en {ruta}")


def main():
    ap = argparse.ArgumentParser(description="Pruebas del #61 entre los dos equipos.")
    ap.add_argument("--env", type=Path, required=True, help=".env de uno de los nodos (para la clave de administración)")
    ap.add_argument("--ca", required=True, help="ruta a ca.crt")
    ap.add_argument("--ip-a", required=True); ap.add_argument("--ip-b", required=True)
    ap.add_argument("--nombre-a", default="nodo-a.bankdoit"); ap.add_argument("--nombre-b", default="nodo-b.bankdoit")
    ap.add_argument("--puerto-a-prim", type=int, default=5441); ap.add_argument("--puerto-a-repl", type=int, default=5442)
    ap.add_argument("--puerto-b-prim", type=int, default=5451); ap.add_argument("--puerto-b-repl", type=int, default=5452)
    ap.add_argument("--iteraciones", type=int, default=20)
    ap.add_argument("--solo-distribucion", action="store_true", help="omite la partición y la caída")
    ap.add_argument("--simulacion", metavar="PREFIJO", help="ensayo local: el script hace las acciones con Docker")
    ap.add_argument("--proyecto-sim", default="bankdoit-ensayo")
    ap.add_argument("--evidencia", type=Path, default=Path(__file__).resolve().parent.parent / "evidencia" / "evidencia_dos_equipos.md")
    args = ap.parse_args()
    env = leer_env(args.env)
    args.usuario, args.base, args.clave = env.get("POSTGRES_USER", "bankdoit"), env.get("POSTGRES_DB", "bankdoit"), env["POSTGRES_PASSWORD"]
    args.red = f"{args.proyecto_sim}_default"
    # libpq interpreta "\\" como escape dentro de comillas: la ruta va con diagonales normales.
    args.ca = Path(args.ca).resolve().as_posix()
    if not Path(args.ca).is_file():
        sys.exit(f"No existe el certificado de la CA: {args.ca}")
    I = {"a_prim": Instancia("nodo-a-primario-impar", args.nombre_a, args.ip_a, args.puerto_a_prim, args),
         "a_repl": Instancia("nodo-a-replica-par", args.nombre_a, args.ip_a, args.puerto_a_repl, args),
         "b_prim": Instancia("nodo-b-primario-par", args.nombre_b, args.ip_b, args.puerto_b_prim, args),
         "b_repl": Instancia("nodo-b-replica-impar", args.nombre_b, args.ip_b, args.puerto_b_repl, args)}
    sello = time.strftime("%m%d%H%M%S")
    fase_estado(I)
    cuentas, tabla = fase_distribucion(I, sello)
    lat = fase_latencia(I, cuentas, sello, args.iteraciones)
    if not args.solo_distribucion:
        fase_particion(I, args, cuentas, sello)
        fase_caida(I, args, cuentas, sello)
    evidencia(args.evidencia, args, tabla, lat)
    print(">>> TODAS LAS COMPROBACIONES PASARON" if not fallos else f">>> {fallos} comprobación(es) fallaron")
    sys.exit(1 if fallos else 0)


if __name__ == "__main__":
    main()
