import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_oficial/dados/cidade.dart';
import 'package:tempo_oficial/dados/fontes.dart';
import 'package:tempo_oficial/dados/http_cache.dart';
import 'package:tempo_oficial/dados/repositorio.dart';
import 'package:tempo_oficial/telas/alertas.dart';

const _queluz = Cidade(
    nome: 'Queluz', uf: 'SP', geocode: 3541901, latitude: -22.5392, longitude: -44.7734);

/// Internet de mentira: cada endereço responde quando o teste mandar.
class _HttpControlado extends HttpCache {
  final pedidos = <String, Completer<String>>{};

  Completer<String> pedido(String trecho) =>
      pedidos.entries.firstWhere((e) => e.key.contains(trecho)).value;

  bool pediu(String trecho) => pedidos.keys.any((k) => k.contains(trecho));

  void falharTudo() {
    for (final c in pedidos.values) {
      if (!c.isCompleted) c.completeError(Exception('sem internet'));
    }
  }

  @override
  Future<RespostaFonte> obter(Uri uri,
      {Encoding codificacao = utf8,
      Duration limite = const Duration(seconds: 20),
      bool somenteGuardado = false}) async {
    final corpo = await pedidos.putIfAbsent('$uri', Completer<String>.new).future;
    return RespostaFonte(corpo, DateTime.now(), doCache: false);
  }
}

String _estacao(String nome, double temperatura) {
  final h = DateTime.now().toUtc();
  String dois(int n) => '$n'.padLeft(2, '0');
  return jsonEncode({
    'estacao': {
      'NOME': nome,
      'CODIGO': 'A000',
      'LATITUDE': '-22.54',
      'LONGITUDE': '-44.77',
    },
    'dados': {
      'DT_MEDICAO': '${h.year}-${dois(h.month)}-${dois(h.day)}',
      'HR_MEDICAO': '${dois(h.hour)}00',
      'TEM_INS': '$temperatura',
    },
  });
}

String _estimativa() {
  final h = DateTime.now();
  return jsonEncode({
    'current': {'time': h.toIso8601String(), 'temperature_2m': 30.0, 'wind_speed_10m': 5.0},
  });
}

Future<void> _respirar() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a medição aparece sem esperar as fontes lentas nem os alertas', () async {
    final http = _HttpControlado();
    final repo = Repositorio(http: http, cidade: _queluz);
    final fim = repo.atualizar();
    await _respirar();
    http.pedido('estacao/proxima').complete(_estacao('QUELUZ', 21));
    await _respirar();
    expect(repo.medicao?.temperatura, 21);
    expect(repo.carregando, isTrue);
    expect(repo.conferindoAlertas, isTrue);
    http.falharTudo();
    await _respirar();
    http.falharTudo();
    while (repo.carregando) {
      await _respirar();
      http.falharTudo();
    }
    await fim;
    expect(repo.medicao?.temperatura, 21);
    expect(repo.conferindoAlertas, isFalse);
  });

  test('a estimativa não aparece antes de a estação oficial responder', () async {
    final http = _HttpControlado();
    final repo = Repositorio(http: http, cidade: _queluz);
    final fim = repo.atualizar();
    await _respirar();
    http.pedidos.entries
        .firstWhere((e) => e.key.contains('open-meteo') && e.key.contains('current='))
        .value
        .complete(_estimativa());
    await _respirar();
    expect(repo.estimativaAtual, isNull);
    while (repo.carregando) {
      http.falharTudo();
      await _respirar();
    }
    await fim;
    expect(repo.estimativaAtual?.temperatura, 30);
  });

  test('se a estação oficial demorar, a estimativa aparece em 4 segundos', () async {
    final http = _HttpControlado();
    final repo = Repositorio(http: http, cidade: _queluz);
    final fim = repo.atualizar();
    await _respirar();
    http.pedidos.entries
        .firstWhere((e) => e.key.contains('open-meteo') && e.key.contains('current='))
        .value
        .complete(_estimativa());
    await Future<void>.delayed(const Duration(milliseconds: 4200));
    expect(repo.estimativaAtual?.temperatura, 30);
    // Os alertas também não esperam mais que 3 segundos pelas essenciais.
    expect(http.pediu('avisos/ativos'), isTrue);
    // Quando a oficial chega, ela toma o lugar da estimativa.
    http.pedido('estacao/proxima').complete(_estacao('QUELUZ', 21));
    await _respirar();
    expect(repo.medicao?.temperatura, 21);
    expect(repo.estimativaAtual, isNull);
    while (repo.carregando) {
      http.falharTudo();
      await _respirar();
    }
    await fim;
  });

  test('a cidade nova começa na hora e a resposta atrasada da antiga é ignorada', () async {
    final http = _HttpControlado();
    final repo = Repositorio(http: http, cidade: niteroi);
    var avisosDaAntiga = 0;
    repo.aoObterAlertas = (c, List<Alerta> _) {
      if (c.geocode == niteroi.geocode) avisosDaAntiga++;
    };
    final antiga = repo.atualizar();
    await _respirar();
    final nova = repo.trocarCidade(_queluz);
    await _respirar();
    expect(http.pediu('estacao/proxima/3541901'), isTrue);

    http.pedido('estacao/proxima/3541901').complete(_estacao('QUELUZ', 21));
    http.pedido('estacao/proxima/${niteroi.geocode}').complete(_estacao('NITEROI', 35));
    await _respirar();
    expect(repo.medicao?.estacao, 'QUELUZ');
    expect(repo.carregando, isTrue);

    while (repo.carregando) {
      http.falharTudo();
      await _respirar();
    }
    await antiga;
    await nova;
    expect(repo.cidade.geocode, 3541901);
    expect(repo.medicao?.estacao, 'QUELUZ');
    expect(avisosDaAntiga, 0);
  });

  testWidgets('a tela Alertas avisa que ainda está conferindo', (tester) async {
    final http = _HttpControlado();
    final repo = Repositorio(http: http, cidade: _queluz);
    final fim = repo.atualizar();
    await tester.pumpWidget(MaterialApp(home: TelaAlertas(repo: repo)));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('Conferindo alertas…'), findsOneWidget);
    for (var i = 0; i < 400 && repo.carregando; i++) {
      http.falharTudo();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(repo.carregando, isFalse);
    await fim;
    await tester.pump();
    expect(find.text('Conferindo alertas…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
    repo.dispose();
  });
}
