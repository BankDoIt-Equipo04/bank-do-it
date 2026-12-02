"""Comprobaciones de HTTPS de la API (#105). Solo biblioteca estándar.

    python comprobar_https.py --url https://localhost:8443 --ca ca.crt --ca-ajena ca_no_confiable.crt \
        --partido 42 --seleccion Chivas

Imprime una línea JSON por comprobación: {"prueba", "ok", "obtenido"}.
"""
import argparse
import http.client
import json
import secrets
import socket
import ssl
import urllib.error
import urllib.request
from urllib.parse import urlparse


def resultado(prueba, ok, obtenido):
    print(json.dumps({"prueba": prueba, "ok": bool(ok), "obtenido": str(obtenido)}, ensure_ascii=False))


def pedir(url, contexto, metodo="GET", cuerpo=None, cabeceras=None):
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    peticion = urllib.request.Request(url, datos, {"Content-Type": "application/json", **(cabeceras or {})},
                                      method=metodo)
    try:
        with urllib.request.urlopen(peticion, context=contexto, timeout=15) as r:
            return r.status, r.headers, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, None


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--url", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--ca-ajena", required=True)
    ap.add_argument("--partido", type=int, required=True)
    ap.add_argument("--seleccion", required=True)
    ap.add_argument("--origen-web", default="https://bankdoit-web.example")
    args = ap.parse_args()
    destino = urlparse(args.url)
    confiable = ssl.create_default_context(cafile=args.ca)

    # 1. Certificado y versión de TLS.
    with (socket.create_connection((destino.hostname, destino.port), timeout=10) as crudo,
          confiable.wrap_socket(crudo, server_hostname=destino.hostname) as tls):
        cert = tls.getpeercert()
        nombres = [v for _, v in cert.get("subjectAltName", [])]
        emisor = dict(x[0] for x in cert["issuer"]).get("commonName")
        resultado("El certificado de la API es válido para la CA del proyecto y el nombre del servidor", True,
                  f"{tls.version()} · {tls.cipher()[0]} · emisor {emisor} · SAN {', '.join(nombres)} · "
                  f"vence {cert['notAfter']}")
        resultado("Se negocia TLS 1.2 o superior", tls.version() in ("TLSv1.2", "TLSv1.3"), tls.version())

    # 2. Clientes que no deben poder conectarse.
    try:
        pedir(f"{args.url}/health", ssl.create_default_context(cafile=args.ca_ajena))
        resultado("Un cliente que no confía en la CA del proyecto rechaza el certificado", False, "conectó")
    except urllib.error.URLError as e:
        resultado("Un cliente que no confía en la CA del proyecto rechaza el certificado", True, e.reason)
    try:
        with (socket.create_connection((destino.hostname, destino.port), timeout=10) as crudo,
              confiable.wrap_socket(crudo, server_hostname="otro-servidor.bankdoit")):
            pass
        resultado("Un nombre de servidor distinto al del certificado se rechaza", False, "conectó")
    except ssl.SSLCertVerificationError as e:
        resultado("Un nombre de servidor distinto al del certificado se rechaza", True, e.verify_message)
    try:
        conexion = http.client.HTTPConnection(destino.hostname, destino.port, timeout=10)
        conexion.request("GET", "/health")
        respuesta = conexion.getresponse()
        resultado("HTTP sin cifrar al puerto de la API no obtiene datos", respuesta.status >= 400,
                  f"HTTP {respuesta.status}")
    except (OSError, http.client.HTTPException) as e:
        resultado("HTTP sin cifrar al puerto de la API no obtiene datos", True, type(e).__name__)

    # 3. Cabeceras y flujo de la app por HTTPS.
    estado, cabeceras, salud = pedir(f"{args.url}/health", confiable)
    resultado("GET /health por HTTPS", estado == 200 and salud["estado"] == "activo", f"{estado} · {salud}")
    resultado("Cabecera HSTS (el navegador recuerda usar solo HTTPS)",
              cabeceras.get("Strict-Transport-Security") == "max-age=31536000",
              cabeceras.get("Strict-Transport-Security"))
    alias, clave = "https-" + secrets.token_hex(3), secrets.token_urlsafe(18)
    estado, _, _ = pedir(f"{args.url}/auth/registro", confiable, "POST",
                              {"alias": alias, "password": clave, "saldo_inicial": "300.00"})
    _, _, sesion = pedir(f"{args.url}/auth/login", confiable, "POST", {"alias": alias, "password": clave})
    token, uid = sesion["access_token"], sesion["usuario_id"]
    resultado("Registro e inicio de sesión por HTTPS", estado == 201 and token, f"usuario {uid}")
    estado, _, apuesta = pedir(f"{args.url}/usuarios/{uid}/apuestas", confiable, "POST",
                               {"partido_id": args.partido, "seleccion": args.seleccion, "monto": "20.00",
                                "cuota": "1.90", "origen": "HTTPS"},
                               {"Authorization": f"Bearer {token}", "Idempotency-Key": f"https-{uid}"})
    _, _, saldo = pedir(f"{args.url}/usuarios/{uid}/bankroll", confiable,
                        cabeceras={"Authorization": f"Bearer {token}"})
    resultado("Registrar una apuesta por HTTPS", estado == 201 and saldo["disponible"] == "280.00",
              f"{estado} · apuesta {apuesta['apuesta']['id'] if apuesta else '-'} · saldo {saldo}")

    # 4. CORS para la versión web publicada (lo ajusta Luis).
    peticion = urllib.request.Request(f"{args.url}/health", method="OPTIONS", headers={
        "Origin": args.origen_web, "Access-Control-Request-Method": "GET"})
    try:
        with urllib.request.urlopen(peticion, context=confiable, timeout=10) as r:
            permitido = r.headers.get("access-control-allow-origin")
    except urllib.error.HTTPError as e:
        permitido = e.headers.get("access-control-allow-origin")
    print(json.dumps({"cors_origen": args.origen_web, "cors_permitido": permitido}, ensure_ascii=False))


if __name__ == "__main__":
    main()
