import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:tempo_oficial/util/formatos.dart';

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));
  final agora = DateTime(2026, 11, 30, 7, 45);

  test('dados de hoje mostram o dia e a hora da atualização', () {
    expect(linhaAtualizacao(DateTime(2026, 11, 30, 7, 39), agora: agora),
        'Seg., 30/11 · atualizado 07:39');
  });
  test('dados de ontem ficam claros', () {
    expect(linhaAtualizacao(DateTime(2026, 11, 29, 22, 10), agora: agora),
        'Seg., 30/11 · dados de ontem');
  });
  test('dados mais antigos mostram a data', () {
    expect(linhaAtualizacao(DateTime(2026, 11, 28, 22, 10), agora: agora),
        'Seg., 30/11 · dados de 28/11');
  });
  test('sem dados ainda', () {
    expect(linhaAtualizacao(null, agora: agora), 'Seg., 30/11 · atualizando…');
  });
}
