# Evidencia: evaluación de vulnerabilidades (#99)

Generado por `database/distribuido/probar_vulnerabilidades.ps1` el 2026-12-02 10:54 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`) y la computadora de Osvaldo. El informe con el alcance, los hallazgos y las correcciones está en [docs/seguridad/evaluacion_vulnerabilidades.md](../../../docs/seguridad/evaluacion_vulnerabilidades.md).

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| nmap | Cada instancia expone solo PostgreSQL (5432) en la red interna | 5432/tcp | ✔ |
| TLS | PostgreSQL solo acepta TLS 1.3 | TLSv1.3 | ✔ |
| TLS | Sin cifrados sin secreto perfecto (TLS_RSA) ni CBC | 0 cifrados débiles | ✔ |
| TLS | Calificación mínima de los cifrados (nmap) | A | ✔ |
| nmap | Ningún puerto del proyecto abierto en 192.168.56.1, 100.104.72.64, 192.168.0.27 | 0 abiertos | ✔ |
| ZAP | Sin fallas (FAIL) en el escaneo activo | FAIL-NEW: 0	FAIL-INPROG: 0	WARN-NEW: 1	WARN-INPROG: 0	INFO: 0	IGNORE: 0	PASS: 120 | ✔ |
| ZAP | Cabeceras X-Content-Type-Options y Cross-Origin-Resource-Policy presentes | 0 alertas de cabeceras | ✔ |
| ZAP | La API no respondió con errores internos (500) ni trazas | respuestas: 200×110, 201×1, 307×15, 400×10, 401×4, 403×22, 404×169, 405×20, 422×2500, 429×90, 503×2 | ✔ |
| ZAP | El escaneo llegó a las rutas protegidas con la sesión | 105 respuestas 200 en /usuarios/... | ✔ |
| ZAP | Un usuario normal no entra a las rutas de administración (403) | 22 respuestas 403 | ✔ |
| Login | 30 intentos fallidos seguidos en /auth/login | 401×30 (sin bloqueo: pendiente en #97) | ✔ |

Certificado de PostgreSQL (nmap `ssl-cert`): ssl-cert: Subject: commonName=nodo-a.bankdoit/organizationName=BANKDOIT · Issuer: commonName=BANKDOIT CA de pruebas/organizationName=BANKDOIT · Public Key bits: 2048 · Not valid after:  2027-11-24T01:21:11

Puertos por instancia (nmap `-p-`): Nmap scan report for ensayo-nodo-a-primario-impar (172.29.0.2) · 5432/tcp open  postgresql PostgreSQL DB 9.6.0 or later · Nmap scan report for ensayo-nodo-a-replica-par (172.29.0.4) · 5432/tcp open  postgresql PostgreSQL DB 9.6.0 or later · Nmap scan report for ensayo-nodo-b-primario-par (172.29.0.3) · 5432/tcp open  postgresql PostgreSQL DB 9.6.0 or later · Nmap scan report for ensayo-nodo-b-replica-impar (172.29.0.5) · 5432/tcp open  postgresql PostgreSQL DB 9.6.0 or later

Alertas de OWASP ZAP (todas las de riesgo bajo o mayor):

| Alerta | Riesgo | Instancias |
| --- | --- | --- |
| A Server Error response code was returned by the server | Low (High) | GET /resultados/globales 503; GET /resultados/globales/ 503 |
