import 'dart:convert';

import 'package:flutter/material.dart';

import 'api_apuestas.dart';

class Estadisticas extends StatefulWidget {
  const Estadisticas({super.key, required this.api, required this.partidos});
  final ApiApuestas api;
  final List<Partido> partidos;

  @override
  State<Estadisticas> createState() => _EstadisticasState();
}

class _EstadisticasState extends State<Estadisticas> {
  bool global = false;
  Future<Json>? consulta;

  void cargar(bool globales) {
    setState(() {
      global = globales;
      consulta = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Estadísticas',
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 6),
              Text(
                'Analiza tus resultados y la evolución de tu capital.',
                style: TextStyle(color: Color(0xff758186)),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Wrap(
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                style: ButtonStyle(
                  backgroundColor: WidgetStateProperty.resolveWith(
                    (estados) => estados.contains(WidgetState.selected)
                        ? const Color(0xff006b79)
                        : const Color(0xffe6ebed),
                  ),
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (estados) => estados.contains(WidgetState.selected)
                        ? Colors.white
                        : const Color(0xff66757a),
                  ),
                  side: const WidgetStatePropertyAll(BorderSide.none),
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                segments: const [
                  ButtonSegment(value: false, label: Text('Mis resultados')),
                  ButtonSegment(value: true, label: Text('Globales')),
                ],
                selected: {global},
                onSelectionChanged: (s) => cargar(s.single),
              ),
              IconButton(
                tooltip: 'Actualizar estadísticas',
                onPressed: () => cargar(global),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        Expanded(
          child: FutureBuilder<Json>(
            future: consulta ??= global
                ? widget.api.resultadosGlobales()
                : widget.api.misResultados(),
            builder: (context, estado) {
              if (estado.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (estado.hasError) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        estado.error.toString(),
                        textAlign: TextAlign.center,
                      ),
                      TextButton(
                        onPressed: () => cargar(global),
                        child: const Text('Reintentar'),
                      ),
                    ],
                  ),
                );
              }
              final datos = estado.requireData;
              final corte = DateTime.tryParse(datos['corte_utc'] ?? '')
                  ?.toLocal();
              final formato = MaterialLocalizations.of(context);
              final fecha = corte == null
                  ? null
                  : '${formato.formatMediumDate(corte)} · ${formato.formatTimeOfDay(TimeOfDay.fromDateTime(corte))}';
              final encabezado = Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  fecha == null
                      ? 'Sin corte publicado'
                      : 'Hora de corte (local): $fecha',
                ),
              );
              if (global) {
                final deportes = datos['por_deporte'] as List;
                final encuentros = datos['por_partido'] as List;
                final nombres = {
                  for (final p in widget.partidos) p.id.toString(): p.nombre,
                };
                final filas = <Widget>[
                  encabezado,
                  Text(
                    'Apuestas registradas: ${datos['total_apuestas']}',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (deportes.isEmpty && encuentros.isEmpty)
                    const Text('Sin datos'),
                  if (deportes.isNotEmpty) const _Titulo('Por deporte'),
                  for (final d in deportes)
                    ListTile(
                      title: Text(d['deporte']),
                      trailing: Text('${d['apuestas']}'),
                    ),
                  if (encuentros.isNotEmpty) const _Titulo('Por partido'),
                ];
                return ListView.builder(
                  key: const PageStorageKey('globales'),
                  padding: const EdgeInsets.all(16),
                  itemCount: filas.length + encuentros.length,
                  itemBuilder: (_, i) {
                    if (i < filas.length) return filas[i];
                    final p = encuentros[i - filas.length];
                    return ListTile(
                      title: Text(
                        nombres['${p['partido_id']}'] ??
                            'Partido ${p['partido_id']}',
                      ),
                      trailing: Text('${p['apuestas']}'),
                    );
                  },
                );
              }
              final imagenes = datos['graficas'] as Json;
              final rachas = datos['rachas'] as Json;
              final roi = datos['roi_por_deporte'] as List;
              final montoResuelto = roi.fold<int>(
                0,
                (total, deporte) =>
                    total + centavos(deporte['monto_resuelto'])!,
              );
              final ganancia = double.parse(datos['ganancia_neta']);
              final roiGeneral = montoResuelto == 0
                  ? '—'
                  : '${(ganancia * 10000 / montoResuelto).toStringAsFixed(2)} %';
              final evolucion = _Grafica(
                'Evolución del bankroll y ganancia neta',
                imagenes['evolucion'],
                'Ganancia neta: ${dinero(datos['ganancia_neta'])}',
              );
              final categorias = _Grafica(
                'ROI por deporte',
                imagenes['roi'],
                roi
                    .map((d) => "${d['deporte']}: ${d['roi_porcentaje']} %")
                    .join(' · '),
              );
              final historialRachas = _Grafica(
                'Rachas de apuestas',
                imagenes['rachas'],
                'Mayor racha ganadora: ${rachas['maxima_ganadora']} · Mayor racha perdedora: ${rachas['maxima_perdedora']}',
              );
              return LayoutBuilder(
                builder: (_, limites) {
                  final ancho = limites.maxWidth >= 950;
                  return ListView(
                    key: const PageStorageKey('personales'),
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                    children: [
                      encabezado,
                      LayoutBuilder(
                        builder: (_, espacio) => Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            for (final dato in [
                              ('Ganancia neta', dinero(datos['ganancia_neta'])),
                              (
                                'Mayor racha ganadora',
                                "${rachas['maxima_ganadora']}",
                              ),
                              (
                                'Mayor racha perdedora',
                                "${rachas['maxima_perdedora']}",
                              ),
                              ('ROI general', roiGeneral),
                            ])
                              SizedBox(
                                width:
                                    (espacio.maxWidth - (ancho ? 36 : 12)) /
                                    (ancho ? 4 : 2),
                                child: _Indicador(
                                  dato.$1,
                                  dato.$2,
                                  destacado: dato.$1 == 'Ganancia neta',
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (ancho)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 3, child: evolucion),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 2,
                              child: Column(
                                children: [
                                  categorias,
                                  const SizedBox(height: 16),
                                  historialRachas,
                                ],
                              ),
                            ),
                          ],
                        )
                      else ...[
                        evolucion,
                        const SizedBox(height: 16),
                        categorias,
                        const SizedBox(height: 16),
                        historialRachas,
                      ],
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Titulo extends StatelessWidget {
  const _Titulo(this.texto);
  final String texto;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 6),
    child: Text(texto, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _Grafica extends StatelessWidget {
  const _Grafica(this.titulo, this.imagen, this.resumen);
  final String titulo, resumen;
  final String? imagen;
  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    elevation: 0,
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: Color(0xffe0e6e8)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Titulo(titulo),
          if (imagen == null)
            const Text('Sin datos')
          else ...[
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 650),
                child: Image.memory(
                  base64Decode(imagen!),
                  semanticLabel: titulo,
                ),
              ),
            ),
            Text(resumen),
          ],
        ],
      ),
    ),
  );
}

class _Indicador extends StatelessWidget {
  const _Indicador(this.etiqueta, this.valor, {this.destacado = false});
  final String etiqueta, valor;
  final bool destacado;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: destacado ? const Color(0xff006b79) : Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: destacado ? const Color(0xff006b79) : const Color(0xffe0e6e8),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          etiqueta,
          style: TextStyle(
            fontSize: 12,
            color: destacado
                ? const Color(0xffd5e9ed)
                : const Color(0xff66757a),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          valor,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            color: destacado ? Colors.white : const Color(0xff171b1d),
          ),
        ),
      ],
    ),
  );
}
