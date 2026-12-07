import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:tempo_oficial/dados/fontes.dart';
import 'package:tempo_oficial/dados/notificacoes.dart';

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));
  final agora = DateTime(2026, 12, 7, 5, 5);
  List<Faixa15> faixas(DateTime base, List<double> mm) => [
        for (var i = 0; i < mm.length; i++)
          Faixa15(inicio: base.add(Duration(minutes: 15 * i)), milimetros: mm[i], codigo: 61),
      ];

  test('chuva agora, mesma intensidade: não repete "moderada"', () {
    final f = faixas(DateTime(2026, 12, 7, 5), [1.0, 1.5, 1.2, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.0]);
    final a = avisoDeChuva(f, agora)!;
    final t = linhaChuva(a, f);
    expect(t, 'Chuva moderada agora, até umas 07:15.');
    expect('moderada'.allMatches(t).length, 1);
  });

  test('chuva que aumenta: diz para quanto e quando', () {
    final f = faixas(DateTime(2026, 12, 7, 5, 30), [0.3, 3.0, 0.5, 0.0]);
    final a = avisoDeChuva(f, agora)!;
    expect(linhaChuva(a, f), 'Chuva fraca das 05:30 às 06:15. Aumenta para forte às 05:45.');
  });

  test('chuva longa', () {
    final f = faixas(DateTime(2026, 12, 7, 5), List.filled(10, 0.3));
    final a = avisoDeChuva(f, agora)!;
    expect(linhaChuva(a, f), 'Chuva fraca agora, por mais de 2 horas.');
  });
}
