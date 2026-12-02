# Evidencia: HTTPS de la API (#105)

Generado por `backend/probar_https.ps1` el 2026-12-02 11:43. API en contenedor con `compose.https.yaml` y el certificado `certs/api.crt` de la CA del proyecto, sobre la simulación (proyecto `bankdoit-ensayo`). Opciones de certificado público y pasos para Android, Windows y web: [docs/despliegue.md](../../../docs/despliegue.md#6-https-entre-la-app-y-la-api-105).

| Prueba | Obtenido | |
| --- | --- | --- |
| El contenedor queda healthy atendiendo solo por HTTPS (8443) | healthy | ✔ |
| Solo se publica el puerto HTTPS, en 127.0.0.1 | 8443/tcp -> 127.0.0.1:8443 | ✔ |
| El certificado de la API es válido para la CA del proyecto y el nombre del servidor | TLSv1.3 · TLS_AES_256_GCM_SHA384 · emisor BANKDOIT CA de pruebas · SAN bankdoit-api, api.bankdoit, localhost, 127.0.0.1 · vence Dec  2 17:33:47 2027 GMT | ✔ |
| Se negocia TLS 1.2 o superior | TLSv1.3 | ✔ |
| Un cliente que no confía en la CA del proyecto rechaza el certificado | [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: unable to get local issuer certificate (_ssl.c:1028) | ✔ |
| Un nombre de servidor distinto al del certificado se rechaza | Hostname mismatch, certificate is not valid for 'otro-servidor.bankdoit'. | ✔ |
| HTTP sin cifrar al puerto de la API no obtiene datos | RemoteDisconnected | ✔ |
| GET /health por HTTPS | 200 · {'estado': 'activo', 'proyecto': 'BANKDOIT', 'empresa': 'ROL Studios'} | ✔ |
| Cabecera HSTS (el navegador recuerda usar solo HTTPS) | max-age=31536000 | ✔ |
| Registro e inicio de sesión por HTTPS | usuario 1011 | ✔ |
| Registrar una apuesta por HTTPS | 201 · apuesta 15 · saldo {'disponible': '280.00', 'en_juego': '20.00'} | ✔ |
| comprobar_https.py terminó todas sus comprobaciones | código 0, 9 comprobaciones | ✔ |

CORS para la versión web publicada (`https://bankdoit-web.example`): aún no permitido: falta agregarlo a CORS (Luis).
