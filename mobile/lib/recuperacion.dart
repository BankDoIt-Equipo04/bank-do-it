import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api_apuestas.dart';

const correoSoporte = 'raul.romo.lamas@gmail.com';

Future<void> mostrarCodigo(BuildContext context, Json tarjeta) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Guarda tu código de recuperación'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Usuario: ${tarjeta['alias']}'),
            const SizedBox(height: 12),
            const Text(
              'Guárdalo en un lugar privado. Con este código puedes recuperar tu cuenta aunque olvides tu usuario.',
            ),
            const SizedBox(height: 12),
            SelectableText(tarjeta['codigo'] as String),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: tarjeta['codigo'] as String),
              );
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Código copiado.')),
                );
              }
            },
            child: const Text('Copiar código'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Ya guardé el código'),
          ),
        ],
      ),
    );

class Recuperacion extends StatefulWidget {
  const Recuperacion({super.key, required this.api});
  final ApiApuestas api;
  @override
  State<Recuperacion> createState() => _RecuperacionState();
}

class _RecuperacionState extends State<Recuperacion> {
  final codigo = TextEditingController(),
      clave = TextEditingController(),
      confirmar = TextEditingController();
  bool ocupado = false;
  String? mensaje;
  bool get renovar => widget.api.sesion != null;

  @override
  void dispose() {
    codigo.dispose();
    clave.dispose();
    confirmar.dispose();
    super.dispose();
  }

  Future<void> enviar() async {
    if (ocupado) return;
    final password = clave.text;
    String? error;
    if (!renovar && codigo.text.trim().isEmpty) {
      error = 'Escribe tu código de recuperación.';
    } else if (password.isEmpty ||
        (!renovar &&
            (password.runes.length < 8 || password.runes.length > 128))) {
      error = renovar
          ? 'Escribe tu contraseña actual.'
          : 'Usa entre 8 y 128 caracteres.';
    } else if (!renovar && confirmar.text != password) {
      error = 'Las contraseñas deben coincidir.';
    }
    setState(() {
      mensaje = error;
      ocupado = error == null;
    });
    if (error != null) return;
    try {
      final tarjeta = renovar
          ? await widget.api.renovarCodigo(password)
          : await widget.api.recuperarCuenta(codigo.text.trim(), password);
      if (!mounted) return;
      setState(() => ocupado = false);
      await mostrarCodigo(context, tarjeta);
      if (mounted) Navigator.pop(context, tarjeta['alias'] as String);
    } on FalloApi catch (e) {
      if (mounted) setState(() => mensaje = e.mensaje);
    } finally {
      if (mounted) setState(() => ocupado = false);
    }
  }

  Future<void> soporte() async {
    try {
      if (await launchUrl(Uri(scheme: 'mailto', path: correoSoporte))) return;
    } on PlatformException {
      // El correo también se puede copiar si el dispositivo no tiene cliente.
    }
    if (mounted) {
      setState(
        () => mensaje =
            'Copia la dirección de soporte y escribe desde tu correo.',
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(renovar ? 'Código de recuperación' : 'Recuperar cuenta'),
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  renovar
                      ? 'Confirma tu contraseña para generar un código. El código anterior dejará de funcionar.'
                      : 'Ingresa el código que guardaste al registrarte y elige una contraseña nueva. Recuperarás tu usuario y se cerrarán tus sesiones anteriores.',
                ),
                if (!renovar)
                  TextField(
                    controller: codigo,
                    enabled: !ocupado,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Código de recuperación',
                    ),
                  ),
                TextField(
                  controller: clave,
                  enabled: !ocupado,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: renovar
                        ? 'Contraseña actual'
                        : 'Nueva contraseña',
                  ),
                ),
                if (!renovar)
                  TextField(
                    controller: confirmar,
                    enabled: !ocupado,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Confirmar nueva contraseña',
                    ),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: ocupado ? null : enviar,
                  child: Text(renovar ? 'Generar código' : 'Recuperar cuenta'),
                ),
                if (ocupado) const LinearProgressIndicator(),
                if (mensaje != null)
                  Semantics(liveRegion: true, child: Text(mensaje!)),
                const SizedBox(height: 24),
                const Text(
                  '¿Necesitas ayuda? Escribe a soporte sin compartir tu contraseña ni tu código.',
                ),
                const SelectableText(correoSoporte),
                TextButton(
                  onPressed: soporte,
                  child: const Text('Contactar a soporte'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
