import 'package:flutter/material.dart';

import 'api_apuestas.dart';
import 'mis_apuestas.dart';

const conceptos = {
  'aportacion': 'Aportación simulada',
  'retiro': 'Retiro simulado',
  'saldo_inicial': 'Saldo inicial',
  'reserva': 'Reserva de apuesta',
  'liquidacion': 'Liquidación de apuesta',
};

enum Operacion {
  aportacion('Aportación'),
  retiro('Retiro'),
  limite('Límite semanal');

  const Operacion(this.nombre);
  final String nombre;
}

class PantallaBankroll extends StatefulWidget {
  const PantallaBankroll({
    super.key,
    required this.api,
    required this.historial,
    required this.visible,
    required this.actualizarSaldo,
  });
  final ApiApuestas api;
  final Historial historial;
  final bool visible;
  final VoidCallback actualizarSaldo;
  @override
  State<PantallaBankroll> createState() => _PantallaBankrollState();
}

class _PantallaBankrollState extends State<PantallaBankroll> {
  Future<List<Json>>? movimientos;
  final monto = TextEditingController();
  Operacion? operacion;
  String? tipo;
  DateTimeRange? fechas;
  String? aviso, clave;
  bool enviando = false, incierta = false;

  @override
  void initState() {
    super.initState();
    if (widget.visible) movimientos = widget.api.movimientos();
  }

  @override
  void didUpdateWidget(PantallaBankroll anterior) {
    super.didUpdateWidget(anterior);
    if (widget.visible && !anterior.visible) {
      movimientos = widget.api.movimientos();
    }
  }

  @override
  void dispose() {
    monto.dispose();
    super.dispose();
  }

  void seleccionar(Operacion op) {
    setState(() {
      operacion = op;
      aviso = null;
      clave = ApiApuestas.nuevaClave();
      final limite = widget.historial.limite;
      monto.text = op == Operacion.limite && limite != null
          ? decimal(limite)
          : '';
    });
  }

  Future<void> guardar() async {
    final op = operacion;
    if (enviando || op == null) return;
    final valor = centavos(monto.text);
    final quitarLimite = op == Operacion.limite && monto.text.trim().isEmpty;
    if (!quitarLimite && (valor == null || valor == 0)) {
      setState(
        () => aviso = op == Operacion.limite
            ? 'Escribe un límite positivo o deja el campo vacío para quitarlo.'
            : 'Escribe un monto positivo con hasta dos decimales.',
      );
      return;
    }
    setState(() {
      enviando = true;
      aviso = null;
    });
    try {
      if (op == Operacion.limite) {
        await widget.api.cambiarLimite(quitarLimite ? null : decimal(valor!));
      } else {
        await widget.api.moverSaldo(op.name, decimal(valor!), clave!);
      }
      if (!mounted) return;
      setState(() {
        operacion = null;
        incierta = false;
        aviso = op == Operacion.limite
            ? 'Límite semanal actualizado.'
            : 'Movimiento registrado.';
        movimientos = widget.api.movimientos();
      });
      widget.actualizarSaldo();
    } on FalloApi catch (e) {
      if (!mounted) return;
      setState(() {
        incierta = e.reintentar;
        aviso = incierta
            ? 'La API no confirmó la operación. Reintenta con el mismo importe.'
            : e.mensaje;
        if (!incierta) clave = ApiApuestas.nuevaClave();
      });
    } finally {
      if (mounted) setState(() => enviando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final op = operacion;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text('Bankroll', style: titulo),
        const SizedBox(height: 6),
        const Text(
          'Administra tu capital y mantén el control de tus movimientos.',
          style: TextStyle(color: Color(0xff758186)),
        ),
        const SizedBox(height: 16),
        Resumen(historial: widget.historial),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final opcion in Operacion.values)
              OutlinedButton.icon(
                onPressed: enviando || incierta
                    ? null
                    : () => seleccionar(opcion),
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 16,
                  ),
                  side: const BorderSide(color: Color(0xffd7e0e3)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: Icon(switch (opcion) {
                  Operacion.aportacion => Icons.add,
                  Operacion.retiro => Icons.remove,
                  Operacion.limite => Icons.tune,
                }, size: 18),
                label: Text(opcion.nombre),
              ),
          ],
        ),
        if (op != null) ...[
          const SizedBox(height: 12),
          TextField(
            key: ValueKey(op),
            controller: monto,
            readOnly: enviando || incierta,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              helperText: op == Operacion.limite
                  ? 'Deja el campo vacío para quitar el límite.'
                  : null,
              labelText: op == Operacion.limite
                  ? 'Nuevo límite semanal'
                  : 'Monto de ${op.nombre.toLowerCase()}',
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: enviando ? null : guardar,
                child: Text(incierta ? 'Reintentar' : 'Guardar'),
              ),
              if (!incierta)
                TextButton(
                  onPressed: enviando
                      ? null
                      : () => setState(() {
                          operacion = null;
                          aviso = null;
                        }),
                  child: const Text('Cancelar'),
                ),
            ],
          ),
        ],
        if (aviso != null) Semantics(liveRegion: true, child: Text(aviso!)),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xffe0e6e8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Movimientos',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Actualizar movimientos',
                    icon: const Icon(Icons.refresh),
                    onPressed: () {
                      setState(() {
                        movimientos = widget.api.movimientos();
                      });
                      widget.actualizarSaldo();
                    },
                  ),
                ],
              ),
              const Text(
                'Historial de operaciones de tu bankroll',
                style: TextStyle(fontSize: 12, color: Color(0xff758186)),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: tipo,
                      hint: const Text('Todos los tipos'),
                      items: [
                        const DropdownMenuItem<String>(
                          value: null,
                          child: Text('Todos los tipos'),
                        ),
                        for (final entrada in conceptos.entries)
                          DropdownMenuItem(
                            value: entrada.key,
                            child: Text(entrada.value),
                          ),
                      ],
                      onChanged: (valor) => setState(() => tipo = valor),
                    ),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.date_range, size: 18),
                    label: Text(
                      fechas == null ? 'Filtrar por fecha' : 'Cambiar fechas',
                    ),
                    onPressed: () async {
                      final rango = await showDateRangePicker(
                        context: context,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now(),
                        initialDateRange: fechas,
                      );
                      if (mounted && rango != null) {
                        setState(() => fechas = rango);
                      }
                    },
                  ),
                  if (fechas != null)
                    TextButton(
                      onPressed: () => setState(() => fechas = null),
                      child: const Text('Quitar fechas'),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              FutureBuilder<List<Json>>(
                future: movimientos,
                builder: (context, estado) {
                  if (estado.hasError) return Text(estado.error.toString());
                  if (!estado.hasData) {
                    return widget.visible
                        ? const LinearProgressIndicator()
                        : const SizedBox.shrink();
                  }
                  final filas = estado.requireData.where((fila) {
                    if (tipo != null && fila['tipo'] != tipo) return false;
                    if (fechas == null) return true;
                    final fecha = DateTime.tryParse(fila['creado_en'] ?? '')
                        ?.toLocal();
                    return fecha != null &&
                        !fecha.isBefore(fechas!.start) &&
                        fecha.isBefore(
                          fechas!.end.add(const Duration(days: 1)),
                        );
                  }).toList();
                  if (filas.isEmpty) {
                    return Text(
                      estado.requireData.isEmpty
                          ? 'Aún no hay movimientos.'
                          : 'No hay movimientos con estos filtros.',
                    );
                  }
                  String fecha(Json fila) {
                    final valor = DateTime.tryParse(fila['creado_en'] ?? '')
                        ?.toLocal();
                    if (valor == null) return '—';
                    final formato = MaterialLocalizations.of(context);
                    return '${formato.formatShortDate(valor)} · ${formato.formatTimeOfDay(TimeOfDay.fromDateTime(valor))}';
                  }

                  Widget importe(Json fila) {
                    final positivo =
                        (double.tryParse(
                              fila['cambio_disponible'].toString(),
                            ) ??
                            0) >
                        0;
                    return Text(
                      '${positivo ? '+' : ''}${dinero(fila['cambio_disponible'])}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: positivo
                            ? const Color(0xff006b79)
                            : const Color(0xff171b1d),
                      ),
                    );
                  }

                  return LayoutBuilder(
                    builder: (_, limites) {
                      if (limites.maxWidth >= 650) {
                        return DataTable(
                          headingRowColor: const WidgetStatePropertyAll(
                            Color(0xfff5f7f8),
                          ),
                          columns: const [
                            DataColumn(label: Text('CONCEPTO')),
                            DataColumn(label: Text('FECHA Y HORA')),
                            DataColumn(label: Text('IMPORTE'), numeric: true),
                          ],
                          rows: [
                            for (final fila in filas)
                              DataRow(
                                cells: [
                                  DataCell(
                                    Text(
                                      conceptos[fila['tipo']] ?? 'Movimiento',
                                    ),
                                  ),
                                  DataCell(Text(fecha(fila))),
                                  DataCell(importe(fila)),
                                ],
                              ),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          for (final fila in filas) ...[
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                radius: 16,
                                backgroundColor: const Color(0xffe7f1f3),
                                child: Icon(
                                  (double.tryParse(
                                                fila['cambio_disponible']
                                                    .toString(),
                                              ) ??
                                              0) >
                                          0
                                      ? Icons.south_east
                                      : Icons.north_east,
                                  size: 18,
                                  color: const Color(0xff006b79),
                                ),
                              ),
                              title: Text(
                                conceptos[fila['tipo']] ?? 'Movimiento',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                fecha(fila),
                                style: const TextStyle(fontSize: 11),
                              ),
                              trailing: importe(fila),
                            ),
                            const Divider(height: 1, color: Color(0xffedf0f1)),
                          ],
                        ],
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
