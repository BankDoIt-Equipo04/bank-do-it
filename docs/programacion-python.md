# BANKDOIT · Evidencias de Programación Python

**Issue #95:** Completar y demostrar los requisitos de Programación Python  
**Equipo:** ROL Studios

La evidencia vincula el código de BANKDOIT con pruebas y ejemplos ejecutables. Los ejemplos usan datos simulados y archivos temporales.

| Requisito | Implementación | Evidencia |
| --- | --- | --- |
| Herencia | En [cuentas.py](../backend/app/cuentas.py), `Registro` hereda de `Credenciales`, conserva el alias y ajusta la validación de la contraseña para el registro. | [Pruebas de cuentas](../backend/tests/test_cuentas.py). |
| Polimorfismo | En [seguridad.py](../backend/app/seguridad.py), `SeguridadHTTP` sobrescribe `dispatch` de `BaseHTTPMiddleware`. FastAPI registra el middleware en [main.py](../backend/app/main.py) y el framework llama a esa implementación al procesar cada solicitud. | `test_limite_general_cors_y_health` en [test_seguridad.py](../backend/tests/test_seguridad.py) comprueba el límite a través de solicitudes a la API. |
| SOLID · responsabilidad única | En [seguridad.py](../backend/app/seguridad.py), `SeguridadHTTP` coordina los controles en el flujo HTTP y `RegistroSeguridad` administra los contadores y el registro de auditoría. | `test_auditoria_exito_fallo_denegacion_sin_secretos` comprueba los eventos registrados y que no contengan secretos. |
| Manejo de errores | [bankroll.py](../backend/app/bankroll.py) valida el monto y lanza `SaldoInsuficienteError` si la reserva supera el saldo disponible. | [test_bankroll.py](../backend/tests/test_bankroll.py) prueba montos inválidos y saldo insuficiente. |
| Escritura de CSV | [generar_datos.py](../analytics/generar_datos.py) utiliza `csv.DictWriter` para generar apuestas simuladas. | Se generaron 1,000 filas con semilla `2026`. |
| Lectura de CSV | `limpiar`, en [procesar.py](../analytics/procesar.py), lee el CSV con `pandas.read_csv`, valida los registros y cuenta los descartes por motivo. | Se leyeron 1,000 filas. Quedaron 665 válidas y se descartaron 335. |
| Escritura y lectura de JSON | [procesar.py](../analytics/procesar.py) serializa el resumen con `json.dumps`. [comprobar_https.py](../backend/comprobar_https.py) también usa `json.dumps` para enviar solicitudes y `json.loads` para interpretar respuestas. | Se guardó el resumen en un JSON temporal, se leyó con `json.load` dentro de `with` y se comprobó que coincidiera con el original. |

## Cobertura de los siete requisitos de la rúbrica

| Punto del apartado IV.b | Referencia y evidencia |
| --- | --- |
| 1. Módulos, entorno virtual, estilo y Git | El backend separa [app](../backend/app) y [tests](../backend/tests). Se usa un entorno virtual y el [workflow del backend](../.github/workflows/backend.yml) ejecuta Ruff. La evidencia del #95 se prepara en la rama `issue-95-programacion-python`. Un ejemplo de commit descriptivo es «Habilitar movimientos y presupuesto en PostgreSQL (#87)». |
| 2. Manejo de errores y pruebas | La excepción personalizada `SaldoInsuficienteError` y su prueba están enlazadas arriba. El ejemplo inferior usa `try / except / else / finally` para informar el resultado y limpiar el directorio temporal. |
| 3. Archivos y pandas | [generar_datos.py](../analytics/generar_datos.py) escribe el CSV con `with open` y `csv.DictWriter`. El ejemplo inferior lee el CSV y escribe y lee JSON con administradores de contexto. [procesar.py](../analytics/procesar.py) limpia los datos con pandas. |
| 4. Diseño orientado a objetos | Los ejemplos de herencia, polimorfismo y responsabilidad única están en la tabla anterior. En [bankroll.py](../backend/app/bankroll.py), `Bankroll.reservar(self, monto: Decimal) -> None` concentra la validación y actualización de saldos y muestra las anotaciones de tipo. |
| 5. Base relacional y MongoDB | [postgres.py](../backend/app/postgres.py) usa la interfaz DB-API de psycopg y su administrador de contexto para confirmar o revertir transacciones. [procesar.py](../analytics/procesar.py) publica los resúmenes con PyMongo. Véanse la [evidencia de conexión](../database/distribuido/evidencia/evidencia_conexion_api.md) y la [extracción a MongoDB](../database/distribuido/evidencia/evidencia_analitica.md). |
| 6. Tres gráficas de Matplotlib | [graficas.py](../backend/app/graficas.py) genera la evolución del bankroll, el ROI por deporte y las rachas. [test_apuestas_api.py](../backend/tests/test_apuestas_api.py) registra y resuelve apuestas en una base de prueba y verifica los tres PNG devueltos por la API. |
| 7. Proceso de análisis | [procesar.py](../analytics/procesar.py) valida, audita descartes y agrupa por deporte y partido. [extraer_postgres.py](../analytics/extraer_postgres.py) integra los datos de PostgreSQL. La [evidencia de carga](../database/distribuido/evidencia/evidencia_carga_sintetica.md) registra 100,000 filas leídas y 66,458 válidas. |

## Ejecución

Desde la carpeta `backend` en PowerShell, con el entorno virtual del proyecto:

```powershell
.\.venv\Scripts\python.exe -m pytest -q tests/test_cuentas.py tests/test_bankroll.py
.\.venv\Scripts\python.exe -m pytest -q tests/test_seguridad.py -k "limite_general_cors_y_health or auditoria_exito_fallo_denegacion_sin_secretos"
.\.venv\Scripts\python.exe -m pip install -r ..\analytics\requirements.txt
$env:BANKDOIT_95_CSV = Join-Path $env:TEMP 'bankdoit-95-apuestas.csv'
.\.venv\Scripts\python.exe -m pytest -q tests/test_apuestas_api.py -k resultados_segun_orden_de_liquidacion
.\.venv\Scripts\python.exe ..\analytics\generar_datos.py --registros 1000 --salida $env:BANKDOIT_95_CSV
```

Para leer el CSV y comprobar que el JSON escrito se puede recuperar, ejecuta en la misma terminal:

```powershell
@'
import json
import os
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path("../analytics").resolve()))
from procesar import resumir

csv = Path(os.environ["BANKDOIT_95_CSV"])
carpeta = TemporaryDirectory(prefix="bankdoit-95-")
try:
    with csv.open("rb") as entrada:
        resumen = resumir(entrada.read())

    salida = Path(carpeta.name) / "resumen.json"
    with salida.open("w", encoding="utf-8") as archivo:
        json.dump(resumen, archivo, ensure_ascii=False, indent=2)

    with salida.open("r", encoding="utf-8") as archivo:
        recuperado = json.load(archivo)

    if recuperado != resumen:
        raise ValueError("El JSON recuperado no coincide con el resumen.")
except (OSError, ValueError) as error:
    raise SystemExit(f"Error al procesar los archivos: {error}") from error
else:
    print(f"CSV: {recuperado['auditoria']['leidas']} leidas, {recuperado['auditoria']['validas']} validas")
    print("JSON recuperado correctamente con with")
finally:
    carpeta.cleanup()
'@ | .\.venv\Scripts\python.exe -
```

## Resultados registrados

- Cuentas y bankroll: **10 pruebas aprobadas**, con 1 advertencia.
- CSV: **1,000 filas**, semilla **2026**. SHA-256 observado: `e6e2d2ef2cd2ced010d9f172d5824c1a7d69799193ba3eddd954524e1858216c`.
- Auditoría del CSV: **665 válidas**, 2 duplicadas exactas, 2 con estado inválido y 331 de deportes fuera del catálogo. Los demás motivos tuvieron cero descartes.
- Matplotlib: **1 prueba aprobada** que valida las tres gráficas PNG.
- Validación del archivo JSON: **`JSON recuperado correctamente con with`**.

La sección de SOLID demuestra responsabilidad única. La matriz corresponde al apartado IV.b de los Lineamientos del Proyecto Integrador, versión 5.
