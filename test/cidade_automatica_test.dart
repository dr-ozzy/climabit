import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_oficial/dados/cidade.dart';
import 'package:tempo_oficial/dados/cidade_automatica.dart';
import 'package:tempo_oficial/dados/municipios.dart';
import 'package:tempo_oficial/dados/preferencias.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Municipios mun;
  Cidade c(String nome, String uf) =>
      mun.todos.firstWhere((m) => m.nome == nome && m.uf == uf);

  setUpAll(() async => mun = await Municipios.carregar());

  Future<Preferencias> prefs([Map<String, Object> v = const {}]) {
    SharedPreferences.setMockInitialValues(v);
    return Preferencias.carregar();
  }

  group('cidade dos avisos', () {
    test('acompanha a cidade mostrada', () async {
      final p = await prefs();
      expect(p.cidadeDosAvisos, niteroi);
      await p.mostrar(c('Itajubá', 'MG'));
      expect(p.cidadeDosAvisos.nome, 'Itajubá');
    });

    test('quem atualiza com Niterói gravada e já em Itajubá passa a receber de Itajubá',
        () async {
      final itajuba = c('Itajubá', 'MG');
      final p = await prefs({
        'cidade_avisos': jsonEncode(niteroi.toJson()),
        'cidades_salvas': jsonEncode([niteroi.toJson(), itajuba.toJson()]),
        'cidade_atual': itajuba.geocode,
      });
      expect(p.cidadeFixaDosAvisos, isNull);
      expect(p.cidadeDosAvisos, itajuba);
    });

    test('cidade escolhida de propósito na versão antiga continua fixa', () async {
      final londrina = c('Londrina', 'PR');
      final p = await prefs({'cidade_avisos': jsonEncode(londrina.toJson())});
      await p.mostrar(c('Itajubá', 'MG'));
      expect(p.cidadeDosAvisos, londrina);
      await p.fixarCidadeDosAvisos(null);
      expect(p.cidadeDosAvisos.nome, 'Itajubá');
    });
  });

  group('troca pela localização', () {
    Cidade? nova(double lat, double lon, Cidade mostrada, [Cidade? ultima]) => cidadeNova(
        municipios: mun,
        lat: lat,
        lon: lon,
        mostrada: mostrada,
        ultimaLocalizada: ultima?.geocode);

    test('viagem de Niterói para Itajubá', () {
      expect(nova(-22.4256, -45.4528, niteroi)?.nome, 'Itajubá');
      expect(nova(-22.4256, -45.4528, niteroi, niteroi)?.nome, 'Itajubá');
    });

    test('sem viajar, a cidade escolhida na lista é respeitada', () {
      final itajuba = c('Itajubá', 'MG');
      expect(nova(-22.4256, -45.4528, c('Londrina', 'PR'), itajuba), isNull);
    });

    test('na divisa de dois municípios não fica trocando', () {
      final rio = c('Itajubá', 'MG'), viz = c('Piranguinho', 'MG');
      double meio(double a, double b) => a * .49 + b * .51;
      expect(
          nova(meio(rio.latitude!, viz.latitude!), meio(rio.longitude!, viz.longitude!), rio, rio),
          isNull);
    });

    test('fora da área atendida não troca', () {
      expect(nova(38.72, -9.14, niteroi), isNull); // Lisboa
    });
  });

  test('cidades que entram sozinhas não se acumulam na lista', () async {
    final p = await prefs();
    await p.mostrar(c('Itajubá', 'MG'), automatica: true);
    await p.mostrar(c('Londrina', 'PR'), automatica: true);
    expect(p.cidadesSalvas.map((x) => x.nome), ['Niterói', 'Londrina']);
    await p.mostrar(c('Londrina', 'PR')); // escolhida na mão: passa a ficar
    await p.mostrar(c('Itajubá', 'MG'), automatica: true);
    expect(p.cidadesSalvas.map((x) => x.nome), ['Niterói', 'Londrina', 'Itajubá']);
  });
}
