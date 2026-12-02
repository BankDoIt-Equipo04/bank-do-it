import 'dart:convert';

import 'package:bankdoit/api_apuestas.dart';
import 'package:bankdoit/estadisticas.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final ancho in [320.0, 1200.0]) {
    testWidgets('Estadísticas personales y globales a $ancho', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(ancho, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final cliente = MockClient(
        (r) async => http.Response(
          jsonEncode(
            r.url.path.endsWith('/globales')
                ? {
                    'corte_utc': null,
                    'total_apuestas': 4,
                    'por_deporte': [],
                    'por_partido': [],
                  }
                : {
                    'corte_utc': null,
                    'ganancia_neta': '50.00',
                    'graficas': {
                      'evolucion': null,
                      'roi': null,
                      'rachas': null,
                    },
                    'rachas': {'maxima_ganadora': 2, 'maxima_perdedora': 1},
                    'roi_por_deporte': [
                      {
                        'deporte': 'Fútbol',
                        'monto_resuelto': '100.00',
                        'roi_porcentaje': '100.00',
                      },
                      {
                        'deporte': 'Fútbol americano',
                        'monto_resuelto': '300.00',
                        'roi_porcentaje': '-16.67',
                      },
                    ],
                  },
          ),
          200,
            headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      addTearDown(cliente.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Estadisticas(
              api: ApiApuestas(
                cliente: cliente,
                sesion: const Sesion(1, 'prueba', 'prueba'),
              ),
              partidos: const [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ganancia neta'), findsOneWidget);
      expect(find.text('ROI general'), findsOneWidget);
      expect(find.text('12.50 %'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Globales'));
      await tester.pumpAndSettle();
      expect(find.text('Apuestas registradas: 4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
