@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:bankdoit/api_apuestas.dart';
import 'package:bankdoit/borradores.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('SQLite migra por cuenta y recupera la misma operación tras perder la respuesta', () async {
    sqfliteFfiInit();
    final fabrica = databaseFactoryFfi;
    final carpeta = await Directory.systemTemp.createTemp('bankdoit_sqlite_');
    await fabrica.setDatabasesPath(carpeta.path);
    final ruta = '${carpeta.path}/bankdoit_borradores.db';
    Future<void> cerrar() async => (await fabrica.openDatabase(ruta)).close();
    addTearDown(() async {
      await cerrar();
      await carpeta.delete(recursive: true);
    });
    const borrador = {
      'clave': 'operacion1',
      'creado': '2026-12-01',
      'datos': {'monto': '100.00'},
    };
    final antigua = 'bankdoit.${ApiApuestas.servidor}.3.borrador.operacion1';
    SharedPreferences.setMockInitialValues({antigua: jsonEncode(borrador)});
    final intentos = <String>[];
    final cliente = MockClient((req) async {
      intentos.add(req.headers['Idempotency-Key']!);
      if (intentos.length == 1) throw http.ClientException('Respuesta perdida');
      return http.Response(
        '{"apuesta":{"id":1},"bankroll":{"disponible":"900.00"}}',
        200,
      );
    });
    final api = ApiApuestas(
      cliente: cliente,
      sesion: const Sesion(3, 'prueba', 'demo'),
    );
    Borradores iniciar() => Borradores(api, fabrica: fabrica);
    final primera = iniciar();
    await primera.abrir();
    expect(primera.lista.single, borrador);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(antigua), isFalse);
    final otraCuenta = Borradores(
      ApiApuestas(sesion: const Sesion(4, 'otra', 'demo')),
      fabrica: fabrica,
    );
    await otraCuenta.abrir();
    expect(otraCuenta.lista, isEmpty);
    await primera.guardar({...borrador, 'creado': '2026-12-02'});
    await expectLater(
      primera.enviar(primera.lista.single),
      throwsA(isA<FalloApi>()),
    );
    await cerrar();
    final reinicio = iniciar();
    await reinicio.abrir();
    expect(reinicio.lista.single['creado'], '2026-12-02');
    await reinicio.enviar(reinicio.lista.single);
    expect(intentos, ['operacion1', 'operacion1']);
    await prefs.setString(antigua, jsonEncode(borrador));
    await cerrar();
    final confirmada = iniciar();
    await confirmada.abrir();
    expect(confirmada.lista, isEmpty);
  });
}
