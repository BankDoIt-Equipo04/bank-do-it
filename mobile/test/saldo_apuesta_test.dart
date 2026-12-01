import 'dart:convert';

import 'package:bankdoit/api_apuestas.dart';
import 'package:bankdoit/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final saldo in ['0.00', '10.50']) {
    testWidgets('Explica el saldo disponible de $saldo al registrar', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final api = ApiApuestas(
        sesion: const Sesion(3, 'demo', 'demo'),
        cliente: MockClient((req) async {
          expect(req.method, 'GET');
          if (req.url.path.endsWith('/movimientos')) {
            return http.Response('{"movimientos":[]}', 200);
          }
          return http.Response(
            jsonEncode({
              'bankroll': {'disponible': saldo, 'en_juego': '0.00'},
              'presupuesto': {'usado_centavos': 0, 'limite_centavos': null},
              'partidos': [],
              'apuestas': [],
            }),
            200,
          );
        }),
      );
      await tester.pumpWidget(BankDoItApp(api: api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('+ Registrar apuesta'));
      await tester.pumpAndSettle();
      if (saldo == '0.00') {
        expect(find.text('No tienes saldo para apostar'), findsOneWidget);
        await tester.tap(find.text('Ir a Bankroll'));
        await tester.pumpAndSettle();
        expect(find.text('Aportación'), findsOneWidget);
      } else {
        final campo = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Monto',
        );
        await tester.enterText(campo, '10.51');
        await tester.pumpAndSettle();
        expect(
          find.textContaining(r'Tienes $10.50 disponibles'),
          findsOneWidget,
        );
        await tester.enterText(campo, '10.50');
        await tester.pumpAndSettle();
        expect(find.textContaining('Saldo insuficiente.'), findsNothing);
      }
    });
  }
}
