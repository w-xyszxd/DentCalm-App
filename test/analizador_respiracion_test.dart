import 'dart:math' as math;

import 'package:app_odontologo/services/analizador_respiracion.dart';
import 'package:flutter_test/flutter_test.dart';

/// Simula la banda entre t0 y t1: onda `V:` a 10 Hz y `F:` cada 1 s con
/// el valor que dé [fr] (0 = sin FR válida). Actualiza cada 0.1 s.
void banda(
  AnalizadorRespiracion a,
  double t0,
  double t1,
  int Function(double t) fr,
) {
  var proxF = t0;
  for (var i = 0; t0 + i * 0.1 <= t1 + 1e-9; i++) {
    final t = t0 + i * 0.1;
    a.agregarMuestra(t, 2048 + 120 * math.sin(2 * math.pi * 20 / 60 * t));
    if (t >= proxF - 1e-9) {
      a.agregarFr(t, fr(t).toDouble());
      proxF += 1;
    }
    a.actualizar(t);
  }
}

/// Como el ESP32: F:0 los primeros 15 s y luego [valor].
int Function(double) esp32(int valor) =>
    (t) => t < 15 ? 0 : valor;

void main() {
  test('sin datos: sin señal y sin valor', () {
    final a = AnalizadorRespiracion();
    a.actualizar(5);
    expect(a.estado, EstadoMedicion.sinSenal);
    expect(a.rpm, isNull);
  });

  test('al inicio espera la primera FR del ESP32 sin mostrar valor', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 9, esp32(20));
    expect(a.estado, EstadoMedicion.calibrando);
    expect(a.rpm, isNull);
    expect(a.progresoCalibracion, closeTo(0.6, 0.05));
    expect(a.onda, isNotEmpty); // la onda se dibuja desde el inicio
  });

  test('muestra la FR que envía el ESP32 (no la calcula)', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 20, esp32(23));
    expect(a.estado, EstadoMedicion.valida);
    expect(a.rpm, 23);

    banda(a, 20.1, 25, (_) => 31);
    expect(a.rpm, 31);
  });

  test('F:0 momentáneo: se mantiene la última FR válida', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 20, esp32(20));
    expect(a.rpm, 20);
    expect(a.retenida, isFalse);

    banda(a, 20.1, 40, (_) => 0); // el sensor pierde contacto
    expect(a.estado, EstadoMedicion.retenida);
    expect(a.rpm, 20);
    expect(a.retenida, isTrue);
    expect(a.segundosDesdeUltimaValida, greaterThanOrEqualTo(19));

    banda(a, 40.1, 42, (_) => 26); // nueva FR válida
    expect(a.estado, EstadoMedicion.valida);
    expect(a.rpm, 26);
  });

  test('si el ESP32 nunca da FR válida: sin patrón, sin valor', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 25, (_) => 0);
    expect(a.estado, EstadoMedicion.sinRespiracion);
    expect(a.rpm, isNull);
  });

  test('si dejan de llegar datos: sin señal y vuelve la espera', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 20, esp32(20));
    expect(a.rpm, 20);

    a.actualizar(22);
    expect(a.rpm, 20); // < 3 s sin datos
    a.actualizar(24);
    expect(a.estado, EstadoMedicion.sinSenal);
    expect(a.rpm, isNull);

    banda(a, 30, 35, (_) => 0);
    expect(a.estado, EstadoMedicion.calibrando);
  });

  test('la onda queda centrada en 0 y suavizada', () {
    final a = AnalizadorRespiracion();
    banda(a, 0, 20, esp32(20));
    final vs = a.onda.map((p) => p.v).toList();
    final media = vs.reduce((x, y) => x + y) / vs.length;
    expect(media.abs(), lessThan(10));
    expect(vs.reduce(math.max), greaterThan(50));
    expect(a.onda.last.t, closeTo(0, 0.11));
  });
}
