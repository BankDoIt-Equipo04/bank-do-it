import 'borradores.dart';
import 'api_apuestas.dart';
import 'editar_apuesta.dart';

import 'package:flutter/material.dart';

const titulo = TextStyle(fontSize: 28, fontWeight: FontWeight.bold);
const estados = {
  'pendiente': 'En curso',
  'ganada': 'Ganadas',
  'perdida': 'Perdidas',
  'anulada': 'Anuladas',
};

class Resumen extends StatelessWidget {
  const Resumen({required this.historial, super.key});
  final Historial historial;
  @override
  Widget build(BuildContext context) {
    final limite = historial.limite;
    final porcentaje = limite != null && limite > 0
        ? historial.usado / limite
        : 0.0;
    final activas = historial.apuestas
        .where((a) => a['estado'] == 'pendiente')
        .length;
    Widget tarjeta(String nombre, Widget contenido, {bool destacado = false}) =>
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: destacado ? const Color(0xff006b79) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: destacado
                  ? const Color(0xff006b79)
                  : const Color(0xffe0e6e8),
            ),
          ),
          child: DefaultTextStyle(
            style: TextStyle(
              color: destacado ? Colors.white : const Color(0xff171b1d),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  nombre,
                  style: TextStyle(
                    fontSize: 13,
                    color: destacado
                        ? const Color(0xffd5e9ed)
                        : const Color(0xff66757a),
                  ),
                ),
                const SizedBox(height: 12),
                contenido,
              ],
            ),
          ),
        );
    final saldo = tarjeta(
      'Saldo disponible',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            dinero(historial.disponible),
            style: titulo.copyWith(color: Colors.white),
          ),
          const SizedBox(height: 14),
          const Text('MXN · Saldo actual', style: TextStyle(fontSize: 11)),
        ],
      ),
      destacado: true,
    );
    final juego = tarjeta(
      'En juego',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(dinero(historial.enJuego), style: titulo),
          const SizedBox(height: 14),
          Text(
            '$activas activas',
            style: const TextStyle(fontSize: 11, color: Color(0xff758186)),
          ),
        ],
      ),
    );
    final presupuesto = tarjeta(
      'Presupuesto semanal',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            limite == null
                ? 'Sin límite semanal'
                : '${dinero(decimal(historial.usado))} / ${dinero(decimal(limite))}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          if (limite != null && limite > 0) ...[
            LinearProgressIndicator(
              value: porcentaje.clamp(0, 1),
              minHeight: 7,
              borderRadius: BorderRadius.circular(4),
              color: const Color(0xff006b79),
              backgroundColor: const Color(0xffe5ebed),
            ),
            const SizedBox(height: 8),
            Text(
              '${(porcentaje * 100).round()}% utilizado',
              style: const TextStyle(fontSize: 11),
            ),
          ],
        ],
      ),
    );
    return LayoutBuilder(
      builder: (_, size) => size.maxWidth < 600
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                saldo,
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: juego),
                    const SizedBox(width: 12),
                    Expanded(flex: 3, child: presupuesto),
                  ],
                ),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: saldo),
                const SizedBox(width: 16),
                Expanded(child: juego),
                const SizedBox(width: 16),
                Expanded(child: presupuesto),
              ],
            ),
    );
  }
}

class MisApuestas extends StatefulWidget {
  const MisApuestas({
    required this.borradores,
    required this.movil,
    required this.api,
    required this.historial,
    required this.actualizar,
    required this.irABankroll,
    super.key,
  });
  final Borradores borradores;
  final bool movil;
  final ApiApuestas api;
  final Historial historial;
  final VoidCallback actualizar, irABankroll;
  @override
  State<MisApuestas> createState() => _MisApuestasState();
}

class _MisApuestasState extends State<MisApuestas> {
  int seleccion = 0;

  Future<void> abrir(Widget pagina) async {
    final cambio = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => pagina));
    if (cambio == true && mounted) widget.actualizar();
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.historial;
    final local = widget.borradores;
    final fecha = local.ultimaConsulta;
    final formato = MaterialLocalizations.of(context);

    final filtros = estados.entries.toList();
    final visibles = h.apuestas.where(
      (a) => a['estado'] == filtros[seleccion].key,
    );
    final registrar = FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xff006b79),
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: () async {
        if (!local.saldoPorActualizar && centavos(h.disponible) == 0) {
          final ir = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('No tienes saldo para apostar'),
              content: const Text(
                'Tu saldo disponible es \$0. Para registrar una apuesta, agrega una aportación en Bankroll.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cerrar'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Ir a Bankroll'),
                ),
              ],
            ),
          );
          if (ir == true && mounted) widget.irABankroll();
          return;
        }
        await abrir(Registro(borradores: local, historial: h));
      },
      child: const Text('+ Registrar apuesta'),
    );
    void detalle(Json a) =>
        abrir(Detalle(api: widget.api, apuesta: a, partido: h.encuentro(a)));
    return LayoutBuilder(
      builder: (context, limites) {
        final estrecho = limites.maxWidth < 520;
        final botonAlPie = widget.movil || estrecho;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.all(estrecho ? 16 : 28),
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text('Mis apuestas', style: titulo),
                      ),
                      IconButton(
                        onPressed: widget.actualizar,
                        tooltip: 'Actualizar historial',
                        icon: const Icon(Icons.refresh),
                      ),
                      if (!botonAlPie) registrar,
                    ],
                  ),
                  const Text(
                    'Consulta y administra tu historial de apuestas.',
                    style: TextStyle(color: Color(0xff758186)),
                  ),
                  const SizedBox(height: 20),
                  Resumen(historial: h),
                  const SizedBox(height: 12),
                  if (fecha != null)
                    Text(
                      'Última sincronización del saldo: ${formato.formatShortDate(fecha)} ${formato.formatTimeOfDay(TimeOfDay.fromDateTime(fecha))}',
                    ),
                  if (local.aviso != null) Text(local.aviso!),
                  for (final b in local.lista)
                    ListTile(
                      title: Text(
                        'Borrador · ${b['datos']['seleccion']} · ${dinero(b['datos']['monto'])}',
                      ),
                      subtitle: Text(
                        b['exceso'] != null
                            ? 'La API solicita aceptar un exceso de ${dinero(decimal(b['exceso']))}.'
                            : b['error'] ?? 'Pendiente de sincronizar',
                      ),
                      trailing: b['error'] == null
                          ? null
                          : Wrap(
                              children: [
                                if (b['exceso'] != null)
                                  TextButton(
                                    child: const Text('Aceptar exceso'),
                                    onPressed: () async {
                                      await local.guardar({
                                        ...b,
                                        'error': null,
                                        'exceso': null,
                                        'datos': {
                                          ...b['datos'],
                                          'exceso_aceptado': decimal(
                                            b['exceso'],
                                          ),
                                        },
                                      });
                                      if (mounted) widget.actualizar();
                                    },
                                  ),
                                TextButton(
                                  child: const Text('Descartar'),
                                  onPressed: () async {
                                    await local.quitar(b['clave']);
                                    if (mounted) widget.actualizar();
                                  },
                                ),
                              ],
                            ),
                    ),
                  const SizedBox(height: 20),
                  if (botonAlPie) ...[registrar, const SizedBox(height: 24)],
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xffe0e6e8)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Historial de apuestas',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 12),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final (i, filtro) in filtros.indexed)
                                Semantics(
                                  selected: seleccion == i,
                                  child: TextButton(
                                    onPressed: () =>
                                        setState(() => seleccion = i),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: seleccion == i
                                            ? const Color(0xffe7f1f3)
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '${filtro.value} (${h.apuestas.where((a) => a["estado"] == filtro.key).length})',
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                        const SizedBox(height: 16),
                        if (visibles.isEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.all(16),
                            child: Icon(
                              Icons.receipt_long_outlined,
                              size: 36,
                              color: Color(0xff006b79),
                            ),
                          ),
                          Text(
                            seleccion == 0
                                ? 'Sin apuestas en curso.'
                                : 'Sin apuestas ${filtros[seleccion].value.toLowerCase()}.',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                        ] else if (widget.movil)
                          for (final a in visibles)
                            Card.outlined(
                              child: ListTile(
                                onTap: () => detalle(a),
                                title: Text(
                                  h.encuentro(a),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                subtitle: Text(
                                  'Selección: ${a["seleccion"]} · Monto: ${dinero(a["monto"])} · Cuota: ${a["cuota"]}',
                                ),
                                trailing: const Icon(Icons.chevron_right),
                              ),
                            )
                        else
                          LayoutBuilder(
                            builder: (_, area) => SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minWidth: area.maxWidth,
                                ),
                                child: DataTable(
                                  columnSpacing: 18,
                                  horizontalMargin: 12,
                                  headingRowColor: const WidgetStatePropertyAll(
                                    Color(0xffeeeeee),
                                  ),
                                  columns: [
                                    for (final col in [
                                      'Partido',
                                      'Selección',
                                      'Monto',
                                      'Cuota',
                                      '',
                                    ])
                                      DataColumn(label: Text(col)),
                                  ],
                                  rows: [
                                    for (final a in visibles)
                                      DataRow(
                                        cells: [
                                          DataCell(Text(h.encuentro(a))),
                                          DataCell(Text(a['seleccion'])),
                                          DataCell(Text(dinero(a['monto']))),
                                          DataCell(Text(a['cuota'])),
                                          DataCell(
                                            TextButton(
                                              onPressed: () => detalle(a),
                                              child: const Text('Ver detalle'),
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
