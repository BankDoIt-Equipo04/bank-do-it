import 'dart:convert';

import 'package:bankdoit/api_apuestas.dart';
import 'package:bankdoit/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('Recuperar sin alias y volver al login con el usuario correcto', (
    tester,
  ) async {
    final cliente = MockClient((req) async {
      expect(req.url.path, endsWith('/auth/recuperar'));
      expect(jsonDecode(req.body), {
        'codigo': 'codigo-guardado',
        'password': 'Nueva-para-prueba',
      });
      return http.Response(
        jsonEncode({'codigo': 'codigo-nuevo', 'alias': 'RaulDemo'}),
        200,
      );
    });
    addTearDown(cliente.close);
    await tester.pumpWidget(BankDoItApp(api: ApiApuestas(cliente: cliente)));
    await tester.tap(find.text('Olvidé mi usuario o contraseña'));
    await tester.pumpAndSettle();
    final campos = find.byType(TextField);
    await tester.enterText(campos.at(0), 'codigo-guardado');
    await tester.enterText(campos.at(1), 'Nueva-para-prueba');
    await tester.enterText(campos.at(2), 'Nueva-para-prueba');
    final boton = find.widgetWithText(FilledButton, 'Recuperar cuenta');
    await tester.ensureVisible(boton);
    await tester.tap(boton);
    await tester.pumpAndSettle();
    expect(find.text('codigo-nuevo'), findsOneWidget);
    await tester.tap(find.text('Ya guardé el código'));
    await tester.pumpAndSettle();
    expect(find.text('Iniciar sesión'), findsOneWidget);
    expect(find.text('RaulDemo'), findsOneWidget);
  });
}
