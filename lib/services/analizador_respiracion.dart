import 'dart:math' as math;

import 'package:flutter/foundation.dart';

// ===========================================================================
// RECEPCIÓN DE LA FR Y DE LA ONDA RESPIRATORIA DESDE LA BANDA (ESP32-C3)
// ===========================================================================
//
// La RPM la calcula el ESP32 (detección de picos cada 15 s). La app NO
// calcula la FR: solo muestra lo que llega por Bluetooth.
//
//   `F:<rpm>`  cada 1 s. `F:0` = el ESP32 aún no tiene una FR válida.
//   `V:<int>`  onda ya filtrada por el ESP32, ~10 Hz, centrada en 2048.
//
// Al inicio el ESP32 necesita ~15 s de señal antes de enviar la primera FR
// válida: mientras tanto se informa "calibrando" y no se muestra valor.

class ParametrosRespiracion {
  /// Segundos que el ESP32 tarda en enviar la primera FR (su ventana).
  static const double calentamientoSeg = 15;

  /// Si pasado este tiempo el ESP32 sigue enviando `F:0`, se informa que
  /// no detecta un patrón respiratorio estable.
  static const double esperaMaximaSeg = 20;

  /// Sin mensajes de la banda durante este tiempo → "Sin señal".
  static const double sinDatosSeg = 3;

  /// Frecuencia de la rejilla de la gráfica (Hz).
  static const double hz = 10;

  /// Segundos que se muestran en la gráfica de la onda.
  static const double graficaSeg = 20;
}

enum EstadoMedicion {
  /// No llegan datos de la banda.
  sinSenal('Sin señal de la banda'),

  /// Llegan datos pero el ESP32 aún no envía su primera FR válida.
  calibrando('Calculando FR…'),

  /// El ESP32 nunca envió una FR válida (sigue con `F:0`).
  sinRespiracion('No se detecta respiración'),

  /// El ESP32 envía `F:0` momentáneamente (p. ej. el sensor pierde
  /// contacto): se mantiene la última FR válida.
  retenida('Última FR válida'),

  /// Hay una FR válida enviada por el ESP32.
  valida('FR válida');

  final String texto;
  const EstadoMedicion(this.texto);
}

/// Punto de la onda respiratoria para la gráfica.
/// [t]: segundos relativos al instante actual (negativos, hasta 0).
typedef PuntoOnda = ({double t, double v});

class AnalizadorRespiracion extends ChangeNotifier {
  // Onda (V:) de los últimos segundos.
  final List<double> _ts = [];
  final List<double> _vs = [];

  double? _inicioDatos;
  double? _ultimoDato;
  double? _frEsp32;
  double? _ultimaFrValida;
  double? _ultimaFrValidaT;
  double _ahora = 0;

  EstadoMedicion _estado = EstadoMedicion.sinSenal;
  List<PuntoOnda> _onda = const [];

  /// FR a mostrar: la actual del ESP32 o, si envía `F:0` por un momento,
  /// la última válida. Null si nunca hubo una o no llegan datos.
  double? get rpm => switch (_estado) {
    EstadoMedicion.valida => _frEsp32,
    EstadoMedicion.retenida => _ultimaFrValida,
    _ => null,
  };

  /// true si la FR mostrada es la última válida (no una nueva).
  bool get retenida => _estado == EstadoMedicion.retenida;

  /// Segundos desde la última FR válida del ESP32.
  int get segundosDesdeUltimaValida {
    final t = _ultimaFrValidaT;
    return t == null ? 0 : (_ahora - t).floor();
  }

  EstadoMedicion get estado => _estado;

  /// Avance de la espera inicial (0–1).
  double get progresoCalibracion {
    final ini = _inicioDatos;
    if (ini == null) return 0;
    return ((_ahora - ini) / ParametrosRespiracion.calentamientoSeg)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  /// Segundos que faltan (aprox.) para la primera FR del ESP32.
  int get segundosParaCalibrar =>
      ((1 - progresoCalibracion) * ParametrosRespiracion.calentamientoSeg)
          .ceil();

  /// Onda de los últimos segundos, lista para la gráfica.
  List<PuntoOnda> get onda => _onda;

  void _marcarDato(double t) {
    final ult = _ultimoDato;
    // Tras un corte largo se empieza de nuevo (vuelve la espera inicial).
    if (ult != null && t - ult > ParametrosRespiracion.sinDatosSeg) {
      _limpiar();
    }
    _inicioDatos ??= t;
    _ultimoDato = t;
  }

  /// Muestra de la onda (`V:`) recibida en el segundo [t].
  void agregarMuestra(double t, double valor) {
    if (!valor.isFinite) return;
    if (_ts.isNotEmpty && t < _ts.last) return; // desordenada
    _marcarDato(t);
    _ts.add(t);
    _vs.add(valor);

    final corte = t - ParametrosRespiracion.graficaSeg - 1;
    var quitar = 0;
    while (quitar < _ts.length && _ts[quitar] < corte) {
      quitar++;
    }
    if (quitar > 0) {
      _ts.removeRange(0, quitar);
      _vs.removeRange(0, quitar);
    }
  }

  /// FR calculada por el ESP32 (`F:`). 0 = sin FR válida.
  void agregarFr(double t, double fr) {
    _marcarDato(t);
    if (fr > 0) {
      _frEsp32 = fr;
      _ultimaFrValida = fr;
      _ultimaFrValidaT = t;
    } else {
      _frEsp32 = null;
    }
  }

  /// Reinicia todo (p. ej. al reanudar tras una pausa).
  void reiniciar() {
    _limpiar();
    _estado = EstadoMedicion.sinSenal;
    notifyListeners();
  }

  /// Actualiza el estado y la onda en el instante [ahora]. Debe llamarse
  /// periódicamente (también cuando no llegan datos, para detectar que
  /// la señal se perdió).
  void actualizar(double ahora) {
    _ahora = ahora;
    final ult = _ultimoDato;

    if (ult == null || ahora - ult > ParametrosRespiracion.sinDatosSeg) {
      if (ult != null) _limpiar();
      _estado = EstadoMedicion.sinSenal;
      notifyListeners();
      return;
    }

    _onda = _ondaParaGrafica(ahora);

    final transcurrido = ahora - _inicioDatos!;
    if (_frEsp32 != null) {
      _estado = EstadoMedicion.valida;
    } else if (_ultimaFrValida != null) {
      // F:0 momentáneo: se queda con la última FR válida hasta que el
      // ESP32 envíe una nueva.
      _estado = EstadoMedicion.retenida;
    } else if (transcurrido < ParametrosRespiracion.esperaMaximaSeg) {
      _estado = EstadoMedicion.calibrando;
    } else {
      _estado = EstadoMedicion.sinRespiracion;
    }
    notifyListeners();
  }

  // -------------------------------------------------------------------------

  void _limpiar() {
    _ts.clear();
    _vs.clear();
    _inicioDatos = null;
    _ultimoDato = null;
    _frEsp32 = null;
    _ultimaFrValida = null;
    _ultimaFrValidaT = null;
    _onda = const [];
  }

  /// Onda re-muestreada a 10 Hz, centrada en 0 y suavizada para que se vea
  /// sinusoidal. Solo es para el dibujo; no se calcula nada con ella.
  List<PuntoOnda> _ondaParaGrafica(double ahora) {
    if (_ts.length < 2) return const [];
    const dt = 1 / ParametrosRespiracion.hz;
    final fin = _ts.last;
    final ini = math.max(_ts.first, ahora - ParametrosRespiracion.graficaSeg);
    final n = ((fin - ini) / dt).floor() + 1;
    if (n < 2) return const [];

    // Re-muestreo con interpolación lineal.
    var y = List<double>.filled(n, 0);
    var j = 0;
    for (var i = 0; i < n; i++) {
      final t = fin - (n - 1 - i) * dt;
      while (j < _ts.length - 2 && _ts[j + 1] < t) {
        j++;
      }
      final t0 = _ts[j], t1 = _ts[j + 1];
      final f = t1 > t0 ? ((t - t0) / (t1 - t0)).clamp(0.0, 1.0) : 0.0;
      y[i] = _vs[j] + (_vs[j + 1] - _vs[j]) * f;
    }

    // Centrar en 0 (el ESP32 la envía centrada en 2048).
    final media = y.reduce((a, b) => a + b) / n;
    for (var i = 0; i < n; i++) {
      y[i] -= media;
    }

    // Suavizado: media móvil de ~1/4 de respiración, 3 pasadas (casi
    // gaussiana) para quitar picos y ruido del dibujo.
    final periodo = 60 / (_frEsp32 ?? _ultimaFrValida ?? 20);
    final mitad = math.max(1, (periodo / 8 * ParametrosRespiracion.hz).round());
    for (var pasada = 0; pasada < 3; pasada++) {
      y = _mediaMovil(y, mitad);
    }

    return [
      for (var i = 0; i < n; i++) (t: fin - (n - 1 - i) * dt - ahora, v: y[i]),
    ];
  }

  static List<double> _mediaMovil(List<double> y, int mitad) {
    final n = y.length;
    final s = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final a = math.max(0, i - mitad), b = math.min(n - 1, i + mitad);
      var acc = 0.0;
      for (var k = a; k <= b; k++) {
        acc += y[k];
      }
      s[i] = acc / (b - a + 1);
    }
    return s;
  }
}
