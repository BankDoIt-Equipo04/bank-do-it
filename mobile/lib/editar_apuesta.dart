import 'package:flutter/material.dart';

import 'api_apuestas.dart';
import 'recuerdo.dart';
import 'borradores.dart';

class Registro extends StatefulWidget {
  const Registro({
    super.key,
    required this.borradores,
    required this.historial,
  });
  final Borradores borradores;
  final Historial historial;
  @override
  State<Registro> createState() => _RegistroState();
}

class _RegistroState extends State<Registro> {
  final form = GlobalKey<FormState>();
  final seleccion = TextEditingController(),
      monto = TextEditingController(),
      cuota = TextEditingController();
  String busqueda = '', clave = ApiApuestas.nuevaClave();
  Partido? elegido;
  bool enviando = false;

  String? error;

  @override
  void dispose() {
    seleccion.dispose();
    monto.dispose();
    cuota.dispose();
    super.dispose();
  }

  Future<bool> confirmar(int exceso) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Presupuesto semanal'),
          content: Text(
            'Con esta apuesta superarías tu presupuesto por ${dinero(decimal(exceso))}.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirmar'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> guardar() async {
    if (enviando || !form.currentState!.validate()) return;
    setState(() {
      enviando = true;
      error = null;
    });
    try {
      final importe = centavos(monto.text)!;
      final limite = widget.historial.limite;
      final datos = <String, dynamic>{
        'partido_id': elegido!.id,
        'seleccion': seleccion.text.trim(),
        'monto': decimal(importe),
        'cuota': decimal(centavos(cuota.text)!),
        'exceso_aceptado': '0.00',
      };
      if (limite != null) {
        final exceso = widget.historial.usado + importe - limite;
        if (exceso > 0) {
          if (!await confirmar(exceso)) return;
          datos['exceso_aceptado'] = decimal(exceso);
        }
      }
      while (mounted) {
        try {
          final b = {
            'clave': clave,
            'datos': datos,
            'creado': DateTime.now().toUtc().toIso8601String(),
          };
          await widget.borradores.guardar(b);
          await widget.borradores.enviar(b);
          if (mounted) Navigator.pop(context, true);
          return;
        } on FalloApi catch (e) {
          if (!mounted) return;
          if (e.reintentar) {
            Navigator.pop(context, true);
            return;
          }
          await widget.borradores.quitar(clave);
          if (!mounted) return;
          final exceso = e.exceso;
          if (exceso == null) {
            setState(() => error = e.mensaje);
            return;
          }
          if (!await confirmar(exceso)) return;
          datos['exceso_aceptado'] = decimal(exceso);
        }
      }
    } finally {
      if (mounted) setState(() => enviando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editable = !enviando;
    final partidos = widget.historial.partidos
        .where((p) => p.nombre.toLowerCase().contains(busqueda.toLowerCase()))
        .toList();
    final amplio = MediaQuery.sizeOf(context).width >= 850;
    Widget panel(String titulo, List<Widget> children) => Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xffe0e6e8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            titulo,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    );
    final evento = panel('Información del evento', [
      TextFormField(
        enabled: editable,
        decoration: const InputDecoration(
          labelText: 'Buscar equipo',
          prefixIcon: Icon(Icons.search),
          hintText: 'Escribe el nombre de un equipo',
        ),
        onChanged: (v) => setState(() {
          busqueda = v.trim();
          if (elegido != null &&
              !elegido!.nombre.toLowerCase().contains(busqueda.toLowerCase())) {
            elegido = null;
          }
        }),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<Partido>(
        key: ValueKey(elegido?.id),
        initialValue: elegido,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: 'Partido',
          helperText: partidos.isEmpty
              ? 'No hay partidos que coincidan.'
              : elegido != null
              ? elegido!.deporte
              : 'Abre la lista para elegir entre ${partidos.length} partidos.',
          helperMaxLines: 2,
        ),
        items: [
          for (final p in partidos)
            DropdownMenuItem(value: p, child: Text(p.nombre)),
        ],
        onChanged: editable ? (v) => setState(() => elegido = v) : null,
        validator: (v) => v == null ? 'Elige un partido.' : null,
      ),
      const SizedBox(height: 12),
      TextFormField(
        enabled: editable,
        controller: seleccion,
        onChanged: (_) => setState(() {}),
        maxLength: 180,
        decoration: const InputDecoration(
          labelText: 'Selección',
          hintText: 'Describe tu selección',
        ),
        validator: (v) =>
            (v ?? '').trim().isEmpty ? 'Escribe tu selección.' : null,
      ),
    ]);
    final financieros = panel('Detalles financieros', [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (campo, control) in [('Monto', monto), ('Cuota', cuota)])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: TextFormField(
                  enabled: editable,
                  controller: control,
                  onChanged: (_) => setState(() {}),
                  autovalidateMode: campo == 'Monto'
                      ? AutovalidateMode.onUserInteraction
                      : AutovalidateMode.disabled,
                  decoration: InputDecoration(
                    labelText: campo,
                    hintText: '0.00',
                    prefixText: campo == 'Monto' ? '\$ ' : null,
                    errorMaxLines: 3,
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (v) {
                    final n = centavos(v ?? '');
                    if (n == null) {
                      return 'Usa un número con hasta dos decimales.';
                    }
                    if (campo == 'Monto' && n <= 0) {
                      return 'El monto debe ser positivo.';
                    }
                    if (campo == 'Monto' &&
                        !widget.borradores.saldoPorActualizar) {
                      final saldo = widget.historial.disponible;
                      final disponible = double.tryParse(saldo);
                      if (disponible != null &&
                          n > (disponible * 100).round()) {
                        return 'Saldo insuficiente. Tienes ${dinero(saldo)} disponibles. Reduce el monto o agrega una aportación en Bankroll.';
                      }
                    }
                    if (campo == 'Cuota' && (n <= 100 || n > 999999)) {
                      return 'Usa una cuota mayor que 1 y de hasta 9999.99.';
                    }
                    return null;
                  },
                ),
              ),
            ),
        ],
      ),
    ]);
    final acciones = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(error!, style: const TextStyle(color: Colors.red)),
          ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xff006b79),
            minimumSize: const Size.fromHeight(48),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: enviando ? null : guardar,
          child: Text(enviando ? 'Guardando…' : 'Guardar apuesta'),
        ),
        TextButton(
          onPressed: enviando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
      ],
    );
    final presupuesto = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xffe7f1f3),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Control de presupuesto',
            style: TextStyle(
              color: Color(0xff006b79),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.historial.limite == null
                ? 'Sin límite semanal configurado.'
                : '${dinero(decimal(widget.historial.usado))} de ${dinero(decimal(widget.historial.limite!))} utilizados esta semana.',
          ),
        ],
      ),
    );
    final resumen = panel('Resumen de la apuesta', [
      for (final dato in [
        ('Partido', elegido?.nombre ?? 'Sin seleccionar'),
        (
          'Selección',
          seleccion.text.trim().isEmpty ? '—' : seleccion.text.trim(),
        ),
        (
          'Monto',
          centavos(monto.text) == null
              ? '—'
              : dinero(decimal(centavos(monto.text)!)),
        ),
        ('Cuota decimal', cuota.text.isEmpty ? '—' : cuota.text),
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(dato.$1, style: const TextStyle(color: Color(0xff758186))),
              const SizedBox(width: 16),
              Expanded(child: Text(dato.$2, textAlign: TextAlign.end)),
            ],
          ),
        ),
      const Text(
        'Verifica los datos antes de guardar',
        style: TextStyle(color: Color(0xff006b79)),
      ),
    ]);
    return PopScope<bool>(
      canPop: !enviando,
      child: Scaffold(
        backgroundColor: const Color(0xfff5f7f8),
        appBar: AppBar(
          title: const Text('Registrar apuesta'),
          backgroundColor: Colors.white,
        ),
        bottomNavigationBar: amplio
            ? null
            : SafeArea(
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: acciones,
                ),
              ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1150),
                child: Form(
                  key: form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Completa los datos para añadir una apuesta a tu historial.',
                        style: TextStyle(color: Color(0xff758186)),
                      ),
                      const SizedBox(height: 20),
                      if (amplio)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 2,
                              child: Column(
                                children: [
                                  evento,
                                  const SizedBox(height: 16),
                                  financieros,
                                ],
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  resumen,
                                  const SizedBox(height: 16),
                                  presupuesto,
                                  const SizedBox(height: 20),
                                  acciones,
                                ],
                              ),
                            ),
                          ],
                        )
                      else ...[
                        evento,
                        const SizedBox(height: 16),
                        financieros,
                        const SizedBox(height: 16),
                        presupuesto,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Detalle extends StatefulWidget {
  const Detalle({
    super.key,
    required this.api,
    required this.apuesta,
    required this.partido,
  });
  final ApiApuestas api;
  final Json apuesta;
  final String partido;
  @override
  State<Detalle> createState() => _DetalleState();
}

class _DetalleState extends State<Detalle> {
  bool guardando = false;
  String? error;
  Future<void> resolver(String resultado) async {
    if (guardando) return;
    setState(() {
      guardando = true;
      error = null;
    });
    try {
      await widget.api.resolver(widget.apuesta['id'], resultado);
      if (mounted) Navigator.pop(context, true);
    } on FalloApi catch (e) {
      if (mounted) setState(() => error = e.mensaje);
    } finally {
      if (mounted) setState(() => guardando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.apuesta;
    return PopScope<bool>(
      canPop: !guardando,
      child: Scaffold(
        appBar: AppBar(title: const Text('Detalle de apuesta')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              widget.partido,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            for (final (nombre, valor) in [
              ('Selección', a['seleccion']),
              ('Monto', dinero(a['monto'])),
              ('Cuota', a['cuota']),
              ('Estado', a['estado']),
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(nombre),
                subtitle: Text(valor),
              ),
            if (a['estado'] == 'pendiente')
              Wrap(
                spacing: 8,
                children: [
                  for (final resultado in ['ganada', 'perdida', 'anulada'])
                    OutlinedButton(
                      onPressed: guardando ? null : () => resolver(resultado),
                      child: Text('Marcar como $resultado'),
                    ),
                ],
              ),
            if (error != null) Text(error!),
            Recuerdo(api: widget.api, apuestaId: a["id"]),
          ],
        ),
      ),
    );
  }
}
