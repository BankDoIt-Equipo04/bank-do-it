import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'api_apuestas.dart';

class Borradores {
  Borradores(this.api, {DatabaseFactory? fabrica})
    : _fabrica =
          fabrica ?? (!kIsWeb && Platform.isAndroid ? databaseFactory : null);
  final DatabaseFactory? _fabrica;
  Database? _db;
  final Map<String, String> _filas = {};
  final ApiApuestas api;
  String get _prefijo => 'bankdoit.${ApiApuestas.servidor}.${api.usuario}.';
  late SharedPreferences _local;
  String get _cola => '${_prefijo}borrador.';
  DateTime? ultimaConsulta;
  Historial? historial;
  String? aviso;
  bool saldoPorActualizar = false;
  final Map<String, Future<void>> _enCurso = {};

  Future<void> abrir() async {
    _local = await SharedPreferences.getInstance();
    final fabrica = _fabrica;
    if (fabrica != null) {
      final ruta = await fabrica.getDatabasesPath();
      final db = await fabrica.openDatabase(
        '$ruta/bankdoit_borradores.db',
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE borrador (cuenta TEXT NOT NULL, clave TEXT NOT NULL, contenido TEXT NOT NULL, PRIMARY KEY (cuenta, clave))',
            );
            await db.execute(
              'CREATE TABLE migracion (cuenta TEXT PRIMARY KEY)',
            );
          },
        ),
      );
      final anteriores = _local
          .getKeys()
          .where((k) => k.startsWith(_cola))
          .toList();
      await db.transaction((tx) async {
        final migrada = await tx.query(
          'migracion',
          where: 'cuenta = ?',
          whereArgs: [_prefijo],
        );
        if (migrada.isNotEmpty) return;
        for (final k in anteriores) {
          final contenido = _local.getString(k)!;
          await tx.insert('borrador', {
            'cuenta': _prefijo,
            'clave': k.substring(_cola.length),
            'contenido': contenido,
          });
        }
        await tx.insert('migracion', {'cuenta': _prefijo});
      });
      // La marca y los datos se confirman juntos antes de limpiar las preferencias.
      for (final k in anteriores) {
        await _local.remove(k);
      }
      final registros = await db.query(
        'borrador',
        where: 'cuenta = ?',
        whereArgs: [_prefijo],
      );
      _filas.clear();
      for (final fila in registros) {
        _filas[fila['clave'] as String] = fila['contenido'] as String;
      }
      _db = db;
    }
    final copia = _local.getString('${_prefijo}historial');
    if (copia != null) {
      final j = jsonDecode(copia);
      historial = Historial(j['historial']);
      ultimaConsulta = DateTime.parse(j['fecha']).toLocal();
    }
  }

  List<Json> get lista => [
    for (final contenido
        in _db == null
            ? _local
                  .getKeys()
                  .where((k) => k.startsWith(_cola))
                  .map((k) => _local.getString(k)!)
            : _filas.values)
      jsonDecode(contenido) as Json,
  ]..sort((a, b) => (a['creado'] as String).compareTo(b['creado']));

  Future<void> guardar(Json b) async {
    final clave = b['clave'] as String;
    final contenido = jsonEncode(b);
    final db = _db;
    if (db != null) {
      try {
        await db.insert('borrador', {
          'cuenta': _prefijo,
          'clave': clave,
          'contenido': contenido,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        _filas[clave] = contenido;
      } on DatabaseException {
        throw FalloApi('No se pudo conservar el borrador en este dispositivo.');
      }
    } else if (!await _local.setString('$_cola$clave', contenido)) {
      throw FalloApi('No se pudo conservar el borrador en este dispositivo.');
    }
  }

  Future<void> quitar(String clave) async {
    final db = _db;
    if (db != null) {
      try {
        await db.delete(
          'borrador',
          where: 'cuenta = ? AND clave = ?',
          whereArgs: [_prefijo, clave],
        );
        _filas.remove(clave);
      } on DatabaseException {
        throw FalloApi('No se pudo actualizar el borrador local.');
      }
    } else if (!await _local.remove('$_cola$clave')) {
      throw FalloApi('No se pudo actualizar el borrador local.');
    }
  }

  Future<void> enviar(Json b) {
    final clave = b['clave'] as String;
    return _enCurso.putIfAbsent(
      clave,
      () => _enviar(b, clave).whenComplete(() {
        _enCurso.remove(clave);
      }),
    );
  }

  Future<void> _enviar(Json b, String clave) async {
    late final Json res;
    try {
      res = await api.registrar(b['datos'], clave);
    } on FalloApi catch (e) {
      if (!e.reintentar) {
        await guardar({...b, 'error': e.mensaje, 'exceso': e.exceso});
      }
      rethrow;
    }
    aviso =
        'Apuesta #${res['apuesta']['id']} confirmada. Saldo disponible: ${dinero(res['bankroll']['disponible'])}.';
    await quitar(clave);
  }

  Future<Historial> actualizar() async {
    for (final b in lista.where((b) => b['error'] == null)) {
      try {
        await enviar(b);
      } on FalloApi catch (e) {
        if (e.reintentar) break;
      }
    }
    try {
      final h = await api.cargar();
      final ahora = DateTime.now();
      await _local.setString(
        '${_prefijo}historial',
        jsonEncode({
          'historial': h.datos,
          'fecha': ahora.toUtc().toIso8601String(),
        }),
      );
      saldoPorActualizar = false;
      historial = h;
      ultimaConsulta = ahora;
      return h;
    } on FalloApi catch (e) {
      saldoPorActualizar = e.reintentar;
      if (!e.reintentar || historial == null) rethrow;
      return historial!;
    }
  }
}
