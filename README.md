# BANKDOIT

Proyecto Integrador del Equipo 04 de Ingeniería en Sistemas Computacionales de la Universidad Autónoma de Aguascalientes.

BANKDOIT permite registrar apuestas deportivas simuladas, llevar el control del saldo y del presupuesto semanal, consultar el historial y revisar estadísticas de rendimiento. También permite guardar fotos asociadas a las apuestas y recuperar borradores cuando vuelve la conexión. Todas las operaciones usan saldo simulado.

## Acceso a la aplicación

| Plataforma | Cómo abrirla |
| --- | --- |
| Web | Abre [BANKDOIT Web](https://bankdoit-equipo04.github.io/bank-do-it/) en el navegador. |
| Android | [Descarga el APK](https://github.com/BankDoIt-Equipo04/bank-do-it/releases/download/v1.0.0/BANKDOIT-Android-d3c8e16.apk) y ábrelo en tu dispositivo Android para instalar BANKDOIT. |
| Windows | [Descarga el ZIP para Windows x64](https://github.com/BankDoIt-Equipo04/bank-do-it/releases/download/v1.0.0/BANKDOIT-Windows-x64-d3c8e16.zip), extrae todo su contenido y abre el `.exe` desde la carpeta extraída. |
| API | Consulta la [documentación interactiva](https://desktop-4q0gqns.taile8f005.ts.net/docs) o verifica la disponibilidad en [`/health`](https://desktop-4q0gqns.taile8f005.ts.net/health). |

Para probar la aplicación, crea una cuenta de prueba con saldo simulado, guarda el código de recuperación en privado e inicia sesión. Registra una apuesta y comprueba que aparezca en el historial. La demo pública depende de que la API y los nodos requeridos estén encendidos.

## Ejecutar la demo local en Windows

Instala Git, Python 3.13, Flutter y Chrome. Desde PowerShell, clona el repositorio y arranca la API de demostración con SQLite.

```powershell
git clone https://github.com/BankDoIt-Equipo04/bank-do-it.git
cd bank-do-it\backend
py -3.13 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe -m app.datos_demo
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Deja esa terminal abierta. En otra terminal, entra a la carpeta `mobile` de la misma copia y ejecuta:

```powershell
flutter pub get
flutter run -d chrome --dart-define=API_URL=http://127.0.0.1:8000
```

Comprueba el estado de la API en [localhost:8000/health](http://127.0.0.1:8000/health). Para otros destinos y pruebas de Flutter, consulta la [guía de la aplicación](mobile/README.md).

## Arquitectura y despliegue

La aplicación usa Flutter para Android, web y Windows, y una API REST en Python con FastAPI. El despliegue distribuido usa PostgreSQL en dos equipos. El Nodo A aloja el primario impar y la réplica par. El Nodo B aloja el primario par y la réplica impar. La distribución usa `usuario_id` y la comunicación entre equipos usa Tailscale y TLS. MongoDB almacena los resultados del procesamiento analítico.

- [Guía de despliegue con Docker Compose](docs/despliegue.md)
- [Configuración de PostgreSQL distribuido](database/distribuido/README.md)

## Evidencias

- [Android en un dispositivo físico](https://github.com/BankDoIt-Equipo04/bank-do-it/issues/90#issuecomment-7358751738)
- [Ejecución del paquete Windows en otro equipo](https://github.com/BankDoIt-Equipo04/bank-do-it/issues/91#issuecomment-7362428909)
- [Inicio de sesión y registro de una apuesta en la web](https://github.com/BankDoIt-Equipo04/bank-do-it/issues/92#issuecomment-7362116798)
- [Verificación del despliegue con Docker Compose](database/distribuido/evidencia/evidencia_despliegue.md)

## Integrantes

| Integrante | Responsabilidad principal |
| --- | --- |
| Luis Fernando Barragán Medina | API REST, reglas del bankroll y gráficas de rendimiento. |
| Raúl Romo Lamas | Aplicación Flutter para Android, web y Windows. |
| Osvaldo Yair Serna Salazar | Base de datos distribuida, replicación y pruebas de falla. |

El trabajo se registra en los [issues del proyecto](https://github.com/BankDoIt-Equipo04/bank-do-it/issues).