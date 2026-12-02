import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

String dinero(String valor) =>
    '\$${valor.endsWith('.00') ? valor.substring(0, valor.length - 3) : valor}';
String decimal(int centavos) =>
    '${centavos ~/ 100}.${(centavos % 100).toString().padLeft(2, '0')}';
int? centavos(String valor) {
  final partes = valor.trim().replaceAll(',', '.');
  if (!RegExp(r'^\d{1,8}(\.\d{1,2})?$').hasMatch(partes)) return null;
  final numero = partes.split('.');
  return int.parse(numero.first) * 100 +
      (numero.length == 1 ? 0 : int.parse(numero.last.padRight(2, '0')));
}

class Partido {
  Partido(Json j)
    : id = j['id'],
      local = j['local'],
      visitante = j['visitante'],
      deporte = j['deporte'];
  final int id;
  final String local, visitante, deporte;
  String get nombre => '$local vs. $visitante';
}

class Historial {
  final Json datos;
  Historial(Json j)
    : datos = j,
      disponible = j['bankroll']['disponible'],
      enJuego = j['bankroll']['en_juego'],
      usado = j['presupuesto']['usado_centavos'],
      limite = j['presupuesto']['limite_centavos'],
      partidos = [for (final p in j['partidos']) Partido(p)],
      apuestas = List<Json>.from(j['apuestas']);
  final String disponible, enJuego;
  final int usado;
  final int? limite;
  final List<Partido> partidos;
  final List<Json> apuestas;
  String encuentro(Json a) =>
      partidos.where((p) => p.id == a['partido_id']).firstOrNull?.nombre ??
      'Partido ${a["partido_id"]}';
}

class FalloApi implements Exception {
  FalloApi(this.mensaje, {this.exceso, this.reintentar = false});
  final String mensaje;
  final int? exceso;
  final bool reintentar;
  @override
  String toString() => mensaje;
}

class Sesion {
  const Sesion(this.id, this.alias, this.token, {this.administrador = false});
  final bool administrador;
  final int id;
  final String alias, token;
}

class ApiApuestas {
  ApiApuestas({http.Client? cliente, this.sesion})
    : cliente = cliente ?? http.Client();
  final http.Client cliente;
  static const servidor = String.fromEnvironment(
    'API_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );
  final Sesion? sesion;
  void Function()? alCaducar;
  bool _cerrada = false;
  Never caducar() {
    if (!_cerrada) {
      _cerrada = true;
      alCaducar?.call();
    }
    throw FalloApi('La sesión terminó. Vuelve a ingresar.', reintentar: true);
  }

  int get usuario => sesion!.id;
  Map<String, String> get cabecera => {
    'Authorization': 'Bearer ${sesion!.token}',
  };

  Future<Json> crearCuenta(String alias, String password, String saldo) async {
    return _enviar(
      'POST',
      'auth/registro',
      datos: {'alias': alias, 'password': password, 'saldo_inicial': saldo},
    );
  }

  Future<Json> recuperarCuenta(String codigo, String password) =>
      _enviar('POST', 'auth/recuperar', datos: {'codigo': codigo, 'password': password});

  Future<Json> renovarCodigo(String password) =>
      _enviar('POST', 'auth/codigo', datos: {'alias': sesion!.alias, 'password': password});

  Future<ApiApuestas> ingresar(String alias, String password) async {
    final j = await _enviar(
      'POST',
      'auth/login',
      datos: {'alias': alias, 'password': password},
    );
    return ApiApuestas(
      cliente: cliente,
      sesion: Sesion(
        j['usuario_id'],
        j['alias'],
        j['access_token'],
        administrador: j['rol'] == 'administrador',
      ),
    );
  }

  Future<void> salir() async {
    try {
      await _enviar('POST', 'auth/logout');
    } finally {
      _cerrada = true;
    }
  }

  static String nuevaClave() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<Json> _enviar(
    String metodo,
    String ruta, {
    Json? datos,
    String? clave,
  }) async {
    final respuesta = await _solicitar(
      metodo,
      ruta,
      datos: datos,
      clave: clave,
    );
    if (respuesta is Json) return respuesta;
    throw FalloApi('La API devolvió una respuesta inesperada.');
  }

  Future<Object?> _solicitar(
    String metodo,
    String ruta, {
    Json? datos,
    String? clave,
  }) async {
    if (_cerrada) caducar();
    final req = http.Request(metodo, Uri.parse('$servidor/$ruta'));
    if (sesion != null) req.headers.addAll(cabecera);
    if (datos != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(datos);
    }
    if (clave != null) req.headers['Idempotency-Key'] = clave;
    try {
      final res = await cliente
          .send(req)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 429 && (ruta == 'auth/codigo' || ruta == 'auth/recuperar')) {
        throw FalloApi('Demasiados intentos. Espera diez minutos.');
      }
      if (res.statusCode >= 500 ||
          res.statusCode == 408 ||
          res.statusCode == 429) {
        throw FalloApi(
          'La API no pudo confirmar la operación. Reintenta.',
          reintentar: true,
        );
      }
      if (res.statusCode == 401 && sesion != null && ruta != 'auth/logout') {
        caducar();
      }
      if (res.statusCode == 204 ||
          (ruta == 'auth/logout' && res.statusCode == 401)) {
        return <String, dynamic>{};
      }
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (res.statusCode >= 400) {
        final detalle = j is Map ? j['detail'] : null;
        if (res.statusCode == 404 &&
            detalle == 'Not Found' &&
            (ruta.endsWith('/bankroll/movimientos') ||
                ruta.endsWith('/presupuesto'))) {
          throw FalloApi(
            'La API aún no tiene disponible esta función de Bankroll.',
          );
        }
        if (detalle is Map && detalle['exceso_centavos'] is int) {
          throw FalloApi(
            'Presupuesto actualizado',
            exceso: detalle['exceso_centavos'],
          );
        }
        throw FalloApi(switch (detalle) {
          'partido_duplicado' =>
            'Ya existe ese partido a esa hora. Revisa la jornada.',
          'equipos_invalidos' =>
            'Elige dos equipos distintos del mismo deporte.',
          'saldo_insuficiente' when ruta.endsWith('/apuestas') => 'No se registró la apuesta porque el saldo disponible es insuficiente. Reduce el monto o agrega una aportación en Bankroll.',
          'saldo_insuficiente' => 'Saldo insuficiente.',
          'resultado_en_conflicto' => 'La apuesta ya tiene otro resultado. Vuelve al historial y actualiza.',
          _ => detalle is String ? detalle : 'Revisa los datos de la apuesta.',
        });
      }
      return j;
    } on http.ClientException {
      throw FalloApi(
        'No se pudo conectar con la API. Comprueba la conexión y reintenta.',
        reintentar: true,
      );
    } on TimeoutException {
      throw FalloApi(
        'La API tardó en responder. Reintenta con los mismos datos.',
        reintentar: true,
      );
    } on FormatException {
      throw FalloApi(
        'La API devolvió una respuesta inesperada.',
        reintentar: true,
      );
    }
  }

  Future<List<Json>> cuentasAdministradas() async {
    final cuentas = await _solicitar('GET', 'admin/cuentas');
    if (cuentas is! List ||
        !cuentas.every(
          (c) => c is Json && c['alias'] is String && c['estado'] is String,
        )) {
      throw FalloApi('La API no devolvió la lista de cuentas.');
    }
    return List<Json>.from(cuentas);
  }

  Future<List<Json>> catalogoEquipos() async {
    final datos = await _enviar('GET', 'admin/equipos');
    final filas = datos['equipos'];
    if (filas is! List ||
        !filas.every(
          (e) =>
              e is Json &&
              e['equipo_id'] is int &&
              e['nombre'] is String &&
              e['deporte_id'] is int &&
              e['deporte'] is String,
        )) {
      throw FalloApi('La API no devolvió el catálogo de equipos.');
    }
    return List<Json>.from(filas);
  }

  Future<void> crearPartido(Json partido, String clave) async {
    await _enviar('POST', 'admin/partidos', datos: partido, clave: clave);
  }

  Future<Json> misResultados() async {
    final datos = await _enviar(
      'GET',
      'usuarios/$usuario/resultados?graficas=true',
    );
    if (datos['graficas'] is! Json ||
        datos['rachas'] is! Json ||
        datos['roi_por_deporte'] is! List ||
        datos['ganancia_neta'] is! String) {
      throw FalloApi(
        'La API no devolvió las gráficas personales. Comprueba su versión.',
      );
    }
    return datos;
  }

  Future<Json> resultadosGlobales() => _enviar('GET', 'resultados/globales');

  Future<List<Json>> movimientos() async {
    final j = await _enviar('GET', 'usuarios/$usuario/bankroll/movimientos');
    final filas = j['movimientos'];
    if (filas is! List) {
      throw FalloApi('La API no devolvió el historial de movimientos.');
    }
    for (final fila in filas) {
      if (fila is! Json ||
          fila['tipo'] is! String ||
          (fila['creado_en'] != null && fila['creado_en'] is! String) ||
          fila['cambio_disponible'] is! String) {
        throw FalloApi('El formato de los movimientos recibidos no es válido.');
      }
    }
    return List<Json>.from(filas);
  }

  Future<void> moverSaldo(String tipo, String monto, String clave) async {
    await _enviar(
      'POST',
      'usuarios/$usuario/bankroll/movimientos',
      datos: {'tipo': tipo, 'monto': monto},
      clave: clave,
    );
  }

  Future<void> cambiarLimite(String? limite) async {
    await _enviar(
      'PUT',
      'usuarios/$usuario/bankroll/presupuesto',
      datos: {'limite': limite},
    );
  }

  Future<Uint8List?> foto(int id, {Uint8List? contenido}) async {
    if (_cerrada) caducar();
    final uri = Uri.parse('$servidor/usuarios/$usuario/apuestas/$id/recuerdo');
    try {
      final respuesta =
          await (contenido == null
                  ? cliente.get(uri, headers: cabecera)
                  : cliente.put(
                      uri,
                      headers: {
                        ...cabecera,
                        'Content-Type': 'application/octet-stream',
                      },
                      body: contenido,
                    ))
              .timeout(const Duration(seconds: 30));
      if (respuesta.statusCode == 401) caducar();
      if (respuesta.statusCode == 204) return null;
      if (respuesta.statusCode == 200 && contenido == null) {
        return respuesta.bodyBytes;
      }
      throw FalloApi(switch (respuesta.statusCode) {
        413 => 'La imagen excede el límite de 10 MB o 32 megapíxeles.',
        415 => 'Elige una imagen JPEG, PNG o WebP válida.',
        404 => 'No se encontró la apuesta.',
        _ => 'No se pudo acceder al recuerdo. Inténtalo de nuevo.',
      });
    } on http.ClientException {
      throw FalloApi('Comprueba la conexión con la API.');
    } on TimeoutException {
      throw FalloApi('La API tardó en responder. Inténtalo de nuevo.');
    }
  }

  Future<Historial> cargar() async =>
      Historial(await _enviar('GET', 'usuarios/$usuario/historial'));
  Future<Json> registrar(Json datos, String clave) =>
      _enviar('POST', 'usuarios/$usuario/apuestas', datos: datos, clave: clave);

  Future<void> resolver(int id, String resultado) async {
    await _enviar(
      'PUT',
      'usuarios/$usuario/apuestas/$id/resultado',
      datos: {'resultado': resultado},
    );
  }
}
