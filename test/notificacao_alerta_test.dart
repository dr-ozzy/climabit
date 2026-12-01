import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:tempo_oficial/dados/fontes.dart';
import 'package:tempo_oficial/dados/notificacoes.dart';

Alerta _a(String id, String desc, String sev, String cor, DateTime ini, DateTime fim) =>
    Alerta(id: id, descricao: desc, severidade: sev, cor: cor, inicio: ini, fim: fim);

void main() {
  setUpAll(() => initializeDateFormatting('pt_BR'));
  final agora = DateTime(2026, 12, 1, 10);
  test('junta repetidos, mostra o nível mais alto e o horário curto', () {
    final (t, x) = textoNotificacaoAlerta([
      _a('1', 'Tempestade', 'Perigo Potencial', '#FFFE00', DateTime(2026, 12, 1), DateTime(2026, 12, 1, 23, 59)),
      _a('2', 'Tempestade', 'Perigo', '#F96602', DateTime(2026, 12, 1), DateTime(2026, 12, 1, 23, 59)),
    ], 'Niterói', agora);
    expect(t, 'Tempestade em Niterói');
    expect(x, 'Perigo · hoje até 23:59');
  });
  test('eventos diferentes numa linha só; termina amanhã', () {
    final (t, x) = textoNotificacaoAlerta([
      _a('1', 'Chuvas Intensas', 'Perigo Potencial', '#FFFE00', DateTime(2026, 12, 1), DateTime(2026, 12, 2, 12)),
      _a('2', 'Tempestade', 'Perigo', '#F96602', DateTime(2026, 12, 1), DateTime(2026, 12, 1, 23, 59)),
    ], 'Niterói', agora);
    expect(t, 'Tempestade e chuvas intensas em Niterói');
    expect(x, 'Perigo · até amanhã 12:00');
  });
  test('alerta que ainda vai começar', () {
    final (_, x) = textoNotificacaoAlerta([
      _a('1', 'Tempestade', 'Perigo Potencial', '#FFFE00', DateTime(2026, 12, 2), DateTime(2026, 12, 2, 23, 59)),
    ], 'Niterói', agora);
    expect(x, 'Perigo potencial · começa amanhã às 00:00');
  });
}
