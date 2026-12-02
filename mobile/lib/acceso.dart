import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'api_apuestas.dart';
import 'recuperacion.dart';
import 'main.dart' show Marca;

class Acceso extends StatefulWidget {
  const Acceso({super.key, required this.api, required this.alIngresar});
  final ApiApuestas api;
  final ValueChanged<ApiApuestas> alIngresar;
  @override
  State<Acceso> createState() => _AccesoState();
}

class _AccesoState extends State<Acceso> {
  final form = GlobalKey<FormState>();
  final alias = TextEditingController(),
      clave = TextEditingController(),
      saldo = TextEditingController();
  bool registro = false, ocupado = false, visible = false;
  String? mensaje;

  @override
  void dispose() {
    alias.dispose();
    clave.dispose();
    saldo.dispose();
    super.dispose();
  }

  void cambiar(bool crear, [String? aviso]) {
    form.currentState?.reset();
    clave.clear();
    saldo.clear();
    setState(() {
      registro = crear;
      visible = false;
      mensaje = aviso;
    });
  }

  Future<void> enviar() async {
    if (ocupado || !form.currentState!.validate()) return;
    setState(() {
      ocupado = true;
      mensaje = null;
    });
    final nombre = alias.text.trim();
    try {
      if (registro) {
        final tarjeta = await widget.api.crearCuenta(
          nombre,
          clave.text,
          decimal(centavos(saldo.text)!),
        );
        if (!mounted) return;
        setState(() => ocupado = false);
        if (tarjeta['codigo'] is String) await mostrarCodigo(context, tarjeta);
        if (mounted) {
          cambiar(false, 'Cuenta creada. Inicia sesión con tu contraseña.');
          alias.text = nombre;
        }
      } else {
        final cuenta = await widget.api.ingresar(nombre, clave.text);
        if (mounted) widget.alIngresar(cuenta);
      }
    } on FalloApi catch (e) {
      if (mounted) setState(() => mensaje = e.mensaje);
    } finally {
      if (mounted) setState(() => ocupado = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final amplio = MediaQuery.sizeOf(context).width >= 800;
    final formulario = Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!amplio) ...[
                  const Center(child: Marca()),
                  const SizedBox(height: 8),
                  const Center(child: Text('Tu bankroll. Tu control.')),
                  const SizedBox(height: 32),
                ],
                Text(
                  registro ? 'Crear cuenta' : 'Bienvenido de nuevo',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                if (!registro)
                  const Text('Inicia sesión para acceder a tu cuenta.'),
                const SizedBox(height: 24),
                TextFormField(
                  controller: alias,
                  enabled: !ocupado,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Alias',
                    hintText: 'Ingresa tu alias',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  validator: (v) =>
                      RegExp(r'^[a-zA-Z0-9_.-]{3,40}$')
                          .hasMatch(v?.trim() ?? '')
                      ? null
                      : 'Usa de 3 a 40 letras, números, puntos, guiones o guiones bajos.',
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: clave,
                  enabled: !ocupado,
                  obscureText: !visible,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: 'Contraseña',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      tooltip: visible
                          ? 'Ocultar contraseña'
                          : 'Mostrar contraseña',
                      onPressed: ocupado
                          ? null
                          : () => setState(() => visible = !visible),
                      icon: Icon(
                        visible
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                    ),
                  ),
                  onFieldSubmitted: registro ? null : (_) => enviar(),
                  validator: (v) {
                    if (v == null || v.isEmpty) {
                      return 'Escribe tu contraseña.';
                    }
                    if (registro &&
                        (v.runes.length < 8 || v.runes.length > 128)) {
                      return 'Usa entre 8 y 128 caracteres.';
                    }
                    return null;
                  },
                ),
                if (registro) ...[
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: saldo,
                    enabled: !ocupado,
                    decoration: const InputDecoration(
                      labelText: 'Saldo inicial simulado',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onFieldSubmitted: (_) => enviar(),
                    validator: (v) => centavos(v ?? '') == null
                        ? 'Escribe un saldo de cero o mayor, con hasta dos decimales.'
                        : null,
                  ),
                ],
                if (!registro)
                  TextButton(
                    onPressed: ocupado
                        ? null
                        : () async {
                            final nombre = await Navigator.push<String>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => Recuperacion(api: widget.api),
                              ),
                            );
                            if (mounted && nombre != null) {
                              cambiar(
                                false,
                                'Contraseña actualizada. Inicia sesión.',
                              );
                              alias.text = nombre;
                            }
                          },
                    child: const Text('Olvidé mi usuario o contraseña'),
                  ),
                if (ocupado) const LinearProgressIndicator(),
                if (mensaje != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(liveRegion: true, child: Text(mensaje!)),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: ocupado ? null : enviar,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xff006b79),
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  child: Text(registro ? 'Registrar cuenta' : 'Iniciar sesión'),
                ),
                TextButton(
                  onPressed: ocupado ? null : () => cambiar(!registro),
                  child: Text(
                    registro ? 'Volver al inicio de sesión' : 'Crear cuenta',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (amplio) const Expanded(flex: 5, child: _Presentacion()),
            Expanded(flex: 7, child: formulario),
          ],
        ),
      ),
    );
  }
}

class _Presentacion extends StatelessWidget {
  const _Presentacion();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xfff3f7f8),
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Marca(),
              const SizedBox(height: 44),
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xffdce6e8)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'RESUMEN DE BANKROLL · EJEMPLO',
                      style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      r'$12,450.00',
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SvgPicture.asset(
                      'assets/bankroll_grafica.svg',
                      height: 94,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
              const Text(
                'Tu bankroll.',
                style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
              ),
              const Text(
                'Tu control.',
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  color: Color(0xff006b79),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Organiza tus movimientos y analiza tus resultados en un solo lugar.',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
