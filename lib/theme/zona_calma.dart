import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ===========================================================================
// SEMÁFORO DE FRECUENCIA RESPIRATORIA (FR) BASADO EN LA BASAL DE CADA NIÑO
// ===========================================================================
//
// Fleming et al., Lancet 2011; parámetros de diseño, no valores clínicos
// validados.
//
// Las constantes de abajo (k, Δ, T, ventana de basal y rango de referencia)
// son parámetros de diseño de DentCalm. Cambiarlas aquí cambia toda la app.

class ParametrosSemaforo {
  /// Fleming et al., Lancet 2011; parámetros de diseño, no valores clínicos
  /// validados.
  /// k: número de desviaciones estándar sobre la media basal.
  static const double k = 2;

  /// Fleming et al., Lancet 2011; parámetros de diseño, no valores clínicos
  /// validados.
  /// Δ: aumento relativo mínimo sobre la media basal (10 %).
  static const double delta = 0.10;

  /// Fleming et al., Lancet 2011; parámetros de diseño, no valores clínicos
  /// validados.
  /// T: segundos que la FR debe sostenerse sobre el límite para pasar a ámbar.
  static const double sostenidoSeg = 30;

  /// Fleming et al., Lancet 2011; parámetros de diseño, no valores clínicos
  /// validados.
  /// Duración de la medición basal al inicio de la sesión (segundos).
  static const double ventanaBasalSeg = 60;
}

/// Rango de referencia de la FR (rpm) que se usa como umbral.
///
/// Por defecto 18–30 rpm. Algunas guías clínicas usan rangos más
/// estrechos (16–24 o 14–22 rpm); el odontólogo puede elegirlos en Ajustes
/// o desde la pantalla de monitoreo.
enum RangoReferenciaFr {
  general(18, 30, 'Rango general'),
  guia16a24(16, 24, 'Guía clínica (estrecho)'),
  guia14a22(14, 22, 'Guía clínica (más estrecho)');

  /// Por debajo → "FR baja".
  final double min;

  /// Por encima → rojo ("FR alta").
  final double max;
  final String nombre;

  const RangoReferenciaFr(this.min, this.max, this.nombre);

  String get etiqueta => '${min.toInt()}–${max.toInt()} rpm';

  static RangoReferenciaFr desdeNombre(String? n) => RangoReferenciaFr.values
      .firstWhere((r) => r.name == n, orElse: () => RangoReferenciaFr.general);
}

const String _kRangoFr = 'rangoReferenciaFr';

/// Rango de referencia elegido (global, se recuerda entre sesiones).
final ValueNotifier<RangoReferenciaFr> rangoFrNotifier =
    ValueNotifier<RangoReferenciaFr>(RangoReferenciaFr.general);

/// Carga el rango guardado. Se llama en main() antes de runApp.
Future<void> cargarRangoFr() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    rangoFrNotifier.value = RangoReferenciaFr.desdeNombre(
      prefs.getString(_kRangoFr),
    );
  } catch (e) {
    debugPrint('No se pudo leer el rango de FR guardado: $e');
  }
}

Future<void> guardarRangoFr(RangoReferenciaFr rango) async {
  rangoFrNotifier.value = rango;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRangoFr, rango.name);
  } catch (e) {
    debugPrint('No se pudo guardar el rango de FR: $e');
  }
}

enum EstadoSemaforo {
  midiendoBasal('Midiendo basal…', Color(0xFF8A94A3)),
  verde('Respiración estable', Color(0xFF1F9D57)),
  ambar('Activación respiratoria', Color(0xFFE08A1E)),
  rojo('FR alta: revisar llanto, habla o sensor', Color(0xFFD94B4B)),
  baja('FR baja: revisar respiración o sensor', Color(0xFF3B7DD8));

  final String texto;
  final Color color;

  const EstadoSemaforo(this.texto, this.color);
}

/// Motor del semáforo para UNA sesión. Recibe cada muestra de FR con el
/// segundo de la sesión en que llegó.
///
/// 1. Basal: con las muestras de los primeros 60 s calcula μ_b y σ_b.
///    Mientras tanto el estado es "Midiendo basal…".
/// 2. Verde: FR < μ_b + max(k·σ_b, Δ·μ_b).
/// 3. Ámbar: FR ≥ ese límite de forma sostenida durante ≥ T segundos.
/// 4. Rojo: FR > máximo del rango de referencia (aunque la basal sea alta).
///    Azul ("FR baja"): FR < mínimo del rango de referencia.
/// 5. Si μ_b cae fuera del rango de referencia → "Basal fuera de rango".
/// 6. Las muestras en ámbar o rojo no actualizan la basal.
class SemaforoFr {
  /// Rango de referencia (umbral). Puede cambiarse durante la sesión.
  RangoReferenciaFr rango;

  SemaforoFr({this.rango = RangoReferenciaFr.general});

  final List<double> _muestrasBasal = [];
  double? _inicioBasal;
  double? _mediaBasal;
  double? _desvioBasal;
  double? _sobreLimiteDesde;
  double _ultimoT = 0;
  EstadoSemaforo _estado = EstadoSemaforo.midiendoBasal;

  EstadoSemaforo get estado => _estado;

  /// μ_b (rpm). Null mientras se mide la basal.
  double? get mediaBasal => _mediaBasal;

  /// σ_b (rpm). Null mientras se mide la basal.
  double? get desvioBasal => _desvioBasal;

  bool get basalLista => _mediaBasal != null;

  /// Límite verde: μ_b + max(k·σ_b, Δ·μ_b).
  double? get limiteVerde => limiteVerdePara(_mediaBasal, _desvioBasal);

  static double? limiteVerdePara(double? media, double? desvio) {
    if (media == null || desvio == null) return null;
    return media +
        math.max(
          ParametrosSemaforo.k * desvio,
          ParametrosSemaforo.delta * media,
        );
  }

  /// Avance de la medición basal (0 a 1).
  double get progresoBasal {
    if (basalLista) return 1;
    if (_inicioBasal == null) return 0;
    return ((_ultimoT - _inicioBasal!) / ParametrosSemaforo.ventanaBasalSeg)
        .clamp(0, 1)
        .toDouble();
  }

  /// La media basal está fuera del rango de referencia.
  bool get basalFueraDeRango {
    final m = _mediaBasal;
    if (m == null) return false;
    return m < rango.min || m > rango.max;
  }

  /// Segundos seguidos con la FR sobre el límite verde (0 si no lo está).
  double get segundosSobreLimite =>
      _sobreLimiteDesde == null ? 0 : _ultimoT - _sobreLimiteDesde!;

  void agregar(double t, double fr) {
    _ultimoT = t;
    final rojo = fr > rango.max;
    final baja = fr < rango.min;

    // ---- Medición basal ----
    if (!basalLista) {
      _inicioBasal ??= t;
      // Regla 6: una muestra en rojo no entra en la basal.
      if (!rojo) _muestrasBasal.add(fr);
      final transcurrido = t - _inicioBasal!;
      if (transcurrido >= ParametrosSemaforo.ventanaBasalSeg &&
          _muestrasBasal.length >= 2) {
        _calcularBasal();
      }
      _estado = rojo
          ? EstadoSemaforo.rojo
          : baja
          ? EstadoSemaforo.baja
          : EstadoSemaforo.midiendoBasal;
      if (!basalLista) return;
    }

    // ---- Semáforo ----
    final limite = limiteVerde!;
    if (fr >= limite) {
      _sobreLimiteDesde ??= t;
    } else {
      _sobreLimiteDesde = null;
    }
    final ambar =
        _sobreLimiteDesde != null &&
        t - _sobreLimiteDesde! >= ParametrosSemaforo.sostenidoSeg;

    _estado = rojo
        ? EstadoSemaforo.rojo
        : baja
        ? EstadoSemaforo.baja
        : ambar
        ? EstadoSemaforo.ambar
        : EstadoSemaforo.verde;
  }

  /// "Repetir medición": vuelve a medir la basal desde la próxima muestra.
  void reiniciarBasal() {
    _muestrasBasal.clear();
    _inicioBasal = null;
    _mediaBasal = null;
    _desvioBasal = null;
    _sobreLimiteDesde = null;
    _estado = EstadoSemaforo.midiendoBasal;
  }

  void _calcularBasal() {
    final n = _muestrasBasal.length;
    final media = _muestrasBasal.reduce((a, b) => a + b) / n;
    final varianza =
        _muestrasBasal
            .map((x) => (x - media) * (x - media))
            .reduce((a, b) => a + b) /
        (n - 1);
    _mediaBasal = media;
    _desvioBasal = math.sqrt(varianza);
  }
}
