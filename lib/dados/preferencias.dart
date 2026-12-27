import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'cidade.dart';

/// Escolhas do usuário, guardadas só no aparelho (fora do backup do Android).
class Preferencias {
  Preferencias._(this._p);

  final SharedPreferences _p;

  static Future<Preferencias> carregar() async {
    final p = Preferencias._(await SharedPreferences.getInstance());
    await p._migrarCidadeDosAvisos();
    return p;
  }

  /// Até a 1.27.5 a cidade dos avisos era sempre gravada (Niterói, se ninguém escolhesse) e
  /// não acompanhava a cidade mostrada. Só fica fixa a que foi escolhida de propósito.
  Future<void> _migrarCidadeDosAvisos() async {
    final s = _p.getString(_cidadeAvisosAntiga);
    if (s == null) return;
    final c = Cidade.fromJson(jsonDecode(s) as Map<String, dynamic>);
    if (c != niteroi && c != cidadeAtual) await fixarCidadeDosAvisos(c);
    await _p.remove(_cidadeAvisosAntiga);
  }

  static const _salvas = 'cidades_salvas';
  static const _atual = 'cidade_atual';
  static const _avisos = 'avisos_ligados';
  static const _cidadeAvisosAntiga = 'cidade_avisos';
  static const _cidadeAvisosFixa = 'cidade_avisos_fixa';
  static const _automatica = 'cidade_automatica';
  static const _ultimaLocalizada = 'cidade_localizada';
  static const _salvaSozinha = 'cidade_salva_sozinha';
  static const _intervalo = 'avisos_intervalo_min';
  static const _avisoChuva = 'aviso_chuva';
  static const _nivelAlerta = 'nivel_minimo_alerta';
  static const _silencioIni = 'silencio_inicio';
  static const _silencioFim = 'silencio_fim';
  static const _chuvaModerada = 'chuva_so_moderada';
  static const _resumoNoite = 'resumo_noite';

  List<Cidade> get cidadesSalvas {
    final s = _p.getString(_salvas);
    if (s == null) return [niteroi];
    return [
      for (final j in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
        Cidade.fromJson(j),
    ];
  }

  Future<void> salvarCidades(List<Cidade> l) =>
      _p.setString(_salvas, jsonEncode([for (final c in l) c.toJson()]));

  Cidade get cidadeAtual {
    final g = _p.getInt(_atual);
    final salvas = cidadesSalvas;
    return salvas.firstWhere((c) => c.geocode == g, orElse: () => salvas.first);
  }

  Future<void> definirCidadeAtual(Cidade c) => _p.setInt(_atual, c.geocode);

  /// Mostra [c] e a põe na lista. Uma cidade que entrou sozinha pela localização sai da
  /// lista quando outra entra do mesmo jeito: a lista não vira um histórico de viagens.
  Future<void> mostrar(Cidade c, {bool automatica = false}) async {
    var lista = cidadesSalvas;
    final nova = !lista.contains(c);
    final sozinha = _p.getInt(_salvaSozinha);
    if (automatica && nova) {
      lista = lista.where((s) => s.geocode != sozinha).toList();
      await _p.setInt(_salvaSozinha, c.geocode);
    } else if (!automatica && sozinha == c.geocode) {
      await _p.remove(_salvaSozinha);
    }
    if (nova) await salvarCidades([...lista, c]);
    await definirCidadeAtual(c);
  }

  /// Trocar de cidade sozinho ao abrir o app (nulo = ainda não foi perguntado).
  bool? get cidadeAutomatica => _p.getBool(_automatica);
  Future<void> definirCidadeAutomatica(bool v) => _p.setBool(_automatica, v);

  /// Código do último município em que o celular foi localizado (só o último).
  int? get ultimaLocalizada => _p.getInt(_ultimaLocalizada);
  Future<void> definirUltimaLocalizada(Cidade? c) =>
      c == null ? _p.remove(_ultimaLocalizada) : _p.setInt(_ultimaLocalizada, c.geocode);

  bool get avisosLigados => _p.getBool(_avisos) ?? false;
  Future<void> definirAvisos(bool v) => _p.setBool(_avisos, v);

  /// Avisar quando a chuva (garoa, neve, trovoada) for começar nas próximas 2 horas.
  bool get avisoChuva => _p.getBool(_avisoChuva) ?? false;
  Future<void> definirAvisoChuva(bool v) => _p.setBool(_avisoChuva, v);

  /// Alguma conferência em segundo plano ligada (alertas ou chuva).
  bool get algumAviso => avisosLigados || avisoChuva || resumoNoite;

  /// Notificação à noite com a previsão do dia seguinte (desligada por padrão).
  bool get resumoNoite => _p.getBool(_resumoNoite) ?? false;
  Future<void> definirResumoNoite(bool v) => _p.setBool(_resumoNoite, v);

  /// Cidade fixa dos avisos; nulo = os avisos acompanham a cidade mostrada no app.
  Cidade? get cidadeFixaDosAvisos {
    final s = _p.getString(_cidadeAvisosFixa);
    return s == null ? null : Cidade.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  Cidade get cidadeDosAvisos => cidadeFixaDosAvisos ?? cidadeAtual;

  Future<void> fixarCidadeDosAvisos(Cidade? c) => c == null
      ? _p.remove(_cidadeAvisosFixa)
      : _p.setString(_cidadeAvisosFixa, jsonEncode(c.toJson()));

  /// Alertas que geram aviso: 0 = todos, 1 = laranja e vermelho, 2 = só vermelho.
  int get nivelMinimoAlerta => _p.getInt(_nivelAlerta) ?? 0;
  Future<void> definirNivelMinimoAlerta(int n) => _p.setInt(_nivelAlerta, n);

  /// Horário de silêncio (horas inteiras); nulo = desligado.
  (int, int)? get silencio {
    final i = _p.getInt(_silencioIni), f = _p.getInt(_silencioFim);
    return i == null || f == null ? null : (i, f);
  }

  Future<void> definirSilencio((int, int)? s) async {
    if (s == null) {
      await _p.remove(_silencioIni);
      await _p.remove(_silencioFim);
    } else {
      await _p.setInt(_silencioIni, s.$1);
      await _p.setInt(_silencioFim, s.$2);
    }
  }

  /// Avisar de chuva só quando for moderada ou forte (não garoa nem chuva fraca).
  bool get chuvaSoModerada => _p.getBool(_chuvaModerada) ?? false;
  Future<void> definirChuvaSoModerada(bool v) => _p.setBool(_chuvaModerada, v);

  /// De quanto em quanto tempo conferir os alertas (minutos).
  int get intervaloMin => _p.getInt(_intervalo) ?? 60;
  Future<void> definirIntervalo(int min) => _p.setInt(_intervalo, min);
}
