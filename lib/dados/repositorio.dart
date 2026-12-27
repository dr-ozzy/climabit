import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'alertas_omm.dart';
import 'canada.dart';
import 'estacoes.dart';
import 'cidade.dart';
import 'fontes.dart';
import 'http_cache.dart';
import 'municipios.dart' show semAcento;

/// Situação de uma fonte na última atualização.
class EstadoFonte {
  const EstadoFonte({required this.obtidoEm, required this.doCache, this.erro});

  final DateTime? obtidoEm;
  final bool doCache;
  final String? erro;

  bool get falhou => erro != null;
}

/// Uma consulta completa. Quando a cidade muda, a consulta antiga perde a validade e as
/// respostas atrasadas dela são ignoradas.
class _Rodada {
  const _Rodada(this.numero, {required this.guardado});

  final int numero;

  /// Só as cópias guardadas no aparelho, sem internet (abertura rápida).
  final bool guardado;
}

/// O que cada fonte respondeu para a cidade atual, já lido. Fica guardado entre uma
/// atualização e outra: o valor antigo continua na tela até o novo chegar.
class _Partes {
  Medicao? estacao;
  Medicao? unifei;
  List<VentoAeroporto> aeroportos = [];
  List<DiaPrevisao> diasInmet = [];
  List<DiaPrevisao> diasCptec = [];
  List<DiaPrevisao> diasCanada = [];
  List<HoraChuva> horas = [];
  List<Pluviometro> cemaden = [];
  List<Pluviometro> alertaRio = [];
  EstimativaOpenMeteo? estimativa;

  /// Quem já respondeu (ou falhou). A estimativa só entra no lugar do dado oficial depois
  /// disso, para a tela não mostrar um valor e trocar por outro logo em seguida.
  bool estacaoConferida = false;
  bool aeroportosConferidos = false;
  bool previsaoConferida = false;
}

/// Junta os dados de todas as fontes oficiais e escolhe o mais recente de cada tipo.
class Repositorio extends ChangeNotifier {
  Repositorio({HttpCache? http, Cidade cidade = niteroi})
      : _http = http ?? HttpCache(),
        _cidade = cidade;

  final HttpCache _http;
  Cidade _cidade;

  /// Chamado quando os alertas da cidade são obtidos (para não notificar o que já se viu).
  void Function(Cidade, List<Alerta>)? aoObterAlertas;

  /// Chamado quando o código do CPTEC da cidade é descoberto (para guardar).
  void Function(Cidade)? aoCompletarCidade;

  Cidade get cidade => _cidade;
  bool carregando = false;

  /// A tela mostra os últimos dados guardados enquanto a consulta nova não termina.
  bool mostrandoGuardado = false;

  /// Hora em que os dados guardados foram obtidos (o mais recente deles).
  DateTime? guardadoDe;

  /// Os alertas da cidade atual já foram conferidos na internet (com ou sem sucesso).
  bool alertasConferidos = false;

  /// Ainda não se sabe se há alerta: a tela diz "Conferindo alertas…".
  bool get conferindoAlertas => carregando && !alertasConferidos;

  /// Quanto esperar pelo dado oficial antes de mostrar a estimativa no lugar dele.
  static const _esperaOficial = Duration(seconds: 4);

  /// Quanto a consulta dos alertas (a mais pesada) espera pelas consultas essenciais.
  static const _esperaAlertas = Duration(seconds: 3);

  int _numeroRodada = 0;
  Timer? _relogio;
  _Partes _partes = _Partes();

  bool _vale(_Rodada r) => r.numero == _numeroRodada;

  @override
  void dispose() {
    _numeroRodada++;
    _relogio?.cancel();
    super.dispose();
  }

  /// Abertura rápida: monta a tela com as respostas guardadas no aparelho, sem internet.
  /// Depois disso o app chama [atualizar] para buscar os dados novos.
  Future<void> carregarGuardado() async {
    if (carregando) return;
    guardadoDe = null;
    await _rodar(guardado: true);
  }

  DateTime? atualizadoEm;

  Medicao? medicao;
  List<DiaPrevisao> previsao = [];

  /// Dias depois da previsão oficial, até 16 dias à frente (Open-Meteo, estimativa).
  List<DiaPrevisao> previsaoExtra = [];
  List<Pluviometro> pluviometros = [];
  List<Alerta> alertas = [];
  List<PrevisaoOnda> ondas = [];

  /// Só para Niterói: boletim e sirenes da Defesa Civil municipal.
  String? boletimNiteroi;
  DateTime? boletimObtidoEm;
  List<Sirene> sirenes = [];

  /// Vento do aeroporto mais próximo, quando a estação do INMET não tem o vento
  /// ou quando a medição do aeroporto é mais recente. Nulo = usar o do INMET.
  VentoAeroporto? ventoAeroporto;

  /// Aeroporto mais próximo (até 40 km, boletim de até 3 h) com as nuvens observadas,
  /// usado para o desenho do céu de agora.
  VentoAeroporto? ceuAeroporto;

  /// Estação do INMET guardada como reserva quando uma estação local (UNIFEI) é usada.
  Medicao? medicaoReserva;

  /// Estimativas do Open-Meteo, usadas só quando falta o dado oficial.
  Medicao? estimativaAtual;
  Medicao? ventoEstimado;

  /// Próximas 24 horas: temperatura, chuva e UV (Open-Meteo, estimativa; não há fonte
  /// oficial brasileira por hora).
  List<HoraChuva> chuvaHoraria = [];

  /// Últimas 24 horas do mesmo modelo (Open-Meteo), para comparar agora com ontem.
  List<HoraChuva> horasPassadas = [];

  /// Previsão por hora dos próximos 7 dias (para as rotinas de atividades). As outras
  /// telas usam só [chuvaHoraria] (próximas 25 horas).
  List<HoraChuva> horasSemana = [];

  /// Chuva de 15 em 15 minutos nas próximas 2 horas (Open-Meteo), para o widget dizer
  /// "Chuva às 18:15" quando a chuva estiver perto.
  List<Faixa15> faixas15 = [];

  /// A previsão por hora é oficial (Canadá) e não estimativa de modelo.
  bool horasOficiais = false;
  bool previsaoEstimada = false;

  /// Nome da fonte → situação (INMET estação, INMET previsão, CPTEC...).
  final Map<String, EstadoFonte> fontes = {};

  /// Começa a cidade nova na hora: a consulta da cidade anterior é interrompida.
  Future<void> trocarCidade(Cidade nova) async {
    if (carregando) _http.interromper();
    _cidade = nova;
    _limpar();
    await _rodar(guardado: false);
  }

  void _limpar() {
    medicao = null;
    previsao = [];
    pluviometros = [];
    alertas = [];
    ondas = [];
    boletimNiteroi = null;
    boletimObtidoEm = null;
    sirenes = [];
    ventoAeroporto = null;
    ceuAeroporto = null;
    medicaoReserva = null;
    estimativaAtual = null;
    ventoEstimado = null;
    previsaoEstimada = false;
    chuvaHoraria = [];
    horasSemana = [];
    horasPassadas = [];
    faixas15 = [];
    previsaoExtra = [];
    horasOficiais = false;
    mostrandoGuardado = false;
    guardadoDe = null;
    alertasConferidos = false;
    _partes = _Partes();
    fontes.clear();
  }

  Future<void> atualizar() async {
    if (carregando) return;
    await _rodar(guardado: false);
  }

  Future<void> _rodar({required bool guardado}) async {
    final r = _Rodada(++_numeroRodada, guardado: guardado);
    carregando = true;
    final p = _partes;
    // Na atualização da mesma cidade, o que já está na tela continua até a resposta nova.
    p.estacaoConferida = estimativaAtual != null || medicao?.fonte == 'Aeroporto';
    p.previsaoConferida = previsaoEstimada;
    p.aeroportosConferidos = ventoEstimado != null;
    _relogio?.cancel();
    if (!guardado) {
      _relogio = Timer(_esperaOficial, () {
        p.estacaoConferida = p.aeroportosConferidos = p.previsaoConferida = true;
        _mostrar(r);
      });
    }
    notifyListeners();
    try {
      await (_cidade.noCanada ? _consultarCanada(r, p) : _consultarBrasil(r, p));
    } finally {
      if (_vale(r)) _concluir(r);
    }
  }

  void _concluir(_Rodada r) {
    _relogio?.cancel();
    final p = _partes;
    p.estacaoConferida = p.aeroportosConferidos = p.previsaoConferida = true;
    _montar();
    if (r.guardado) {
      mostrandoGuardado = guardadoDe != null && (medicao != null || previsao.isNotEmpty);
    } else {
      mostrandoGuardado = false;
      alertasConferidos = true;
      atualizadoEm = DateTime.now();
    }
    carregando = false;
    notifyListeners();
  }

  /// Mostra na tela o que chegou até agora. Na abertura com dados guardados tudo chega
  /// junto: a tela é avisada uma vez só, no fim.
  void _mostrar(_Rodada r) {
    if (!_vale(r) || r.guardado) return;
    _montar();
    notifyListeners();
  }

  /// Cada fonte é consultada ao mesmo tempo que as outras e aparece na tela assim que
  /// responde; uma fonte lenta não atrasa as demais.
  Future<void> _consultarBrasil(_Rodada r, _Partes p) async {
    final c = _cidade;
    final temPonto = c.latitude != null && c.longitude != null;

    final essenciais = Future.wait([
      _consultarEstacao(r, c, p),
      _receber(r, 'INMET previsão',
          Uri.parse('https://apiprevmet3.inmet.gov.br/previsao/${c.geocode}'),
          (s) => lerPrevisaoInmet(s, c.geocode), (dias, _) {
        p.diasInmet = dias ?? [];
        if (p.diasInmet.isNotEmpty) p.previsaoConferida = true;
      }),
      if (temPonto) _consultarHoras(r, c, p),
    ]);

    await Future.wait([
      essenciais.then((_) {
        final estacao = fontes['INMET estação'];
        if (_vale(r) && estacao != null && !estacao.falhou && !estacao.doCache) {
          mostrandoGuardado = false;
        }
        _mostrar(r);
      }),
      _consultarAlertas(r, c, essenciais),
      _consultarCptec(r, c, p),
      if (temPonto) _consultarEstimativa(r, c, p),
      if (temPonto) _consultarAeroportos(r, c, p),
      _receber(
          r,
          'Cemaden',
          Uri.parse(
              'https://resources.cemaden.gov.br/graficos/interativo/getJson2.php?uf=${c.uf}'),
          (s) => lerPluviometrosCemaden(s, c.geocode),
          (l, _) => p.cemaden = l ?? []),
      if (c.ehRioDeJaneiro)
        _receber(r, 'Alerta Rio', Uri.parse('http://websirene.rio.rj.gov.br/xml/chuvas.xml'),
            lerPluviometrosAlertaRio, (l, _) => p.alertaRio = l ?? []),
      if (c.ehNiteroi) ...[
        _receber(r, 'Defesa Civil de Niterói (boletim)',
            Uri.parse('https://www.defesacivildeniteroi.com.br/monitoramento/'),
            lerBoletimNiteroi, (texto, resposta) {
          boletimNiteroi = texto;
          boletimObtidoEm = resposta?.obtidoEm;
        }),
        _receber(r, 'Defesa Civil de Niterói (sirenes)',
            Uri.parse('https://svidaniteroi.com.br/mapa_iframe/'), lerSirenesNiteroi,
            (l, _) => sirenes = l ?? []),
      ],
      if (c.ehItajuba)
        _receber(
            r,
            'UNIFEI (estação)',
            Uri.parse(
                'https://meteorologia.unifei.edu.br/homepage/blocks/current/updater.php?interval=20'),
            lerEstacaoUnifei,
            (m, _) => p.unifei = m),
    ]);
  }

  /// Consulta uma fonte, lê a resposta e mostra na tela, se a cidade ainda for a mesma.
  Future<void> _receber<T>(_Rodada r, String nome, Uri uri, T? Function(String) leitor,
      void Function(T?, RespostaFonte?) guardar,
      {Encoding codificacao = utf8}) async {
    final resposta = await _consultar(r, nome, uri, codificacao: codificacao);
    if (!_vale(r)) return;
    guardar(_ler(r, nome, resposta, leitor), resposta);
    _mostrar(r);
  }

  Future<void> _consultarEstacao(_Rodada r, Cidade c, _Partes p) async {
    const nome = 'INMET estação';
    final resposta = await _consultar(
        r, nome, Uri.parse('https://apiprevmet3.inmet.gov.br/estacao/proxima/${c.geocode}'));
    if (!_vale(r)) return;
    var m = _ler(r, nome, resposta, lerEstacaoInmet) ?? p.estacao;
    // Estação escolhida pelo usuário (Detalhes de agora › Trocar estação), se tiver medição
    // recente; senão, fica a automática.
    if (!r.guardado) {
      final escolhida = await estacaoEscolhida(c.geocode);
      if (escolhida != null && escolhida.$1 != m?.codigo) {
        final outra = await medirEscolhida(escolhida, _http);
        if (outra != null && medicaoOficialValida(outra, DateTime.now())) m = outra;
      }
      if (!_vale(r)) return;
    }
    // O INMET mede a distância a partir de um ponto próprio; recalcula a partir da sede.
    if (m != null && c.latitude != null && c.longitude != null) {
      m = comDistanciaDe(m, c.latitude!, c.longitude!);
    }
    p.estacao = m;
    p.estacaoConferida = true;
    _mostrar(r);
  }

  /// Traz também as 24 horas passadas (para "comparado com ontem"); o resto do app usa só
  /// a hora atual em diante.
  Future<void> _consultarHoras(_Rodada r, Cidade c, _Partes p) async {
    const nome = 'Open-Meteo (por hora)';
    final resposta =
        await _consultar(r, nome, _enderecoChuvaHoraria(c.latitude!, c.longitude!));
    if (!_vale(r)) return;
    p.horas = _ler(r, nome, resposta, lerChuvaHoraria) ?? [];
    faixas15 = _ler(r, nome, resposta, lerChuva15min) ?? [];
    _mostrar(r);
  }

  /// Estimativa por modelo: completa o que falta de oficial e traz os dias 8 a 16.
  Future<void> _consultarEstimativa(_Rodada r, Cidade c, _Partes p) => _receber(
      r,
      'Open-Meteo (estimativa)',
      _enderecoOpenMeteo(c.latitude!, c.longitude!),
      lerOpenMeteo,
      (om, _) => p.estimativa = om);

  /// A lista de alertas do INMET é a consulta mais pesada (quase 1 MB, o país inteiro):
  /// começa depois das essenciais, ou em 3 segundos se elas demorarem.
  Future<void> _consultarAlertas(_Rodada r, Cidade c, Future<void> essenciais) async {
    const nome = 'INMET alertas';
    if (!r.guardado) {
      await essenciais.then<void>((_) {}).timeout(_esperaAlertas, onTimeout: () {});
      if (!_vale(r)) return;
    }
    final avisos =
        await _consultar(r, nome, Uri.parse('https://apiprevmet3.inmet.gov.br/avisos/ativos'));
    if (!_vale(r)) return;
    var novos = _ler(r, nome, avisos, (s) => lerAlertasInmet(s, c.geocode));
    if (r.guardado) {
      if (novos != null) alertas = novos;
      return;
    }
    // INMET fora do ar (ou só a cópia antiga guardada): usa a cópia dos avisos do INMET
    // publicada pela OMM. Enquanto isso, mostra a cópia guardada, se houver.
    if (avisos == null || avisos.doCache || novos == null) {
      if (novos != null) {
        alertas = novos;
        _mostrar(r);
      }
      final omm = await _alertasPelaOmm(r, c, semInmet: novos == null);
      if (!_vale(r)) return;
      if (omm != null) novos = omm;
    }
    if (novos != null) {
      alertas = novos;
      aoObterAlertas?.call(c, novos);
    }
    alertasConferidos = true;
    _mostrar(r);
  }

  /// O CPTEC usa um código próprio: previsão e ondas dependem dele.
  Future<void> _consultarCptec(_Rodada r, Cidade c, _Partes p) async {
    final id = c.idCptec ?? await _descobrirIdCptec(r, c);
    if (!_vale(r)) return;
    if (id == null) {
      p.diasCptec = [];
      ondas = [];
      p.previsaoConferida = true;
      _mostrar(r);
      return;
    }
    await Future.wait([
      _receber(r, 'CPTEC/INPE previsão',
          Uri.parse('https://servicos.cptec.inpe.br/XML/cidade/7dias/$id/previsao.xml'),
          lerPrevisaoCptec, (dias, _) => p.diasCptec = dias ?? [],
          codificacao: latin1),
      _consultarOndas(r, id),
    ]);
  }

  /// Cidade do Canadá: tudo vem do serviço meteorológico oficial de lá (ECCC).
  Future<void> _consultarCanada(_Rodada r, _Partes p) async {
    final c = _cidade;
    await Future.wait([
      _receber(r, 'ECCC (Canadá)', enderecoCanada(c.idEccc!), lerCanada, (d, _) {
        var m = d?.medicao;
        if (m != null && c.latitude != null && c.longitude != null) {
          m = comDistanciaDe(m, c.latitude!, c.longitude!);
        }
        p.estacao = m;
        p.diasCanada = d?.dias ?? [];
        p.horas = d?.horas ?? [];
        final novos = d?.alertas;
        if (novos != null) alertas = novos;
        p.estacaoConferida = p.aeroportosConferidos = p.previsaoConferida = true;
        if (!r.guardado) alertasConferidos = true;
      }),
      if (c.latitude != null && c.longitude != null) _consultarEstimativa(r, c, p),
    ]);
  }

  /// Calcula o que a tela mostra a partir do que cada fonte respondeu até agora: escolhe o
  /// dado oficial mais recente e usa a estimativa só para o que ficou sem dado oficial.
  void _montar() {
    final c = _cidade;
    final p = _partes;
    final agora = DateTime.now();

    if (c.noCanada) {
      medicao = p.estacao;
      previsao = p.diasCanada;
      chuvaHoraria = p.horas;
      horasSemana = p.horas;
      horasOficiais = p.horas.isNotEmpty;
    } else {
      medicao = p.estacao;
      medicaoReserva = null;
      final local = escolherEstacaoLocal(p.unifei, medicao, c, agora);
      if (local != null) {
        medicaoReserva = medicao;
        medicao = local;
      }
      ventoAeroporto = escolherVentoAeroporto(p.aeroportos, medicao, c, agora);
      ceuAeroporto = escolherCeuAeroporto(p.aeroportos, c, agora);

      // Sem estação do INMET perto e recente: usa a medição oficial do aeroporto
      // (Aeronáutica, DECEA) a até 30 km, antes de cair na estimativa por modelo.
      final aero = ventoAeroporto;
      if (p.estacaoConferida &&
          !medicaoOficialValida(medicao, agora) &&
          aero != null &&
          aero.temperatura != null &&
          c.latitude != null &&
          aero.distanciaKm(c.latitude!, c.longitude!) <= 30) {
        medicaoReserva = medicao;
        medicao = Medicao(
          fonte: 'Aeroporto',
          estacao: 'Aeronáutica (DECEA) no aeroporto ${aero.nome}, ${aero.codigo}',
          codigo: aero.codigo,
          hora: aero.hora,
          distanciaKm: aero.distanciaKm(c.latitude!, c.longitude!),
          temperatura: aero.temperatura,
          umidade: aero.umidade,
          ventoKmh: aero.ventoKmh,
          rajadaKmh: aero.rajadaKmh,
          ventoDirecao: aero.direcao,
          orvalho: aero.orvalho,
          pressao: aero.pressao,
          visibilidadeKm: aero.visibilidadeKm,
          latitude: aero.latitude,
          longitude: aero.longitude,
        );
      }

      previsao = combinarPrevisoes(p.diasInmet, p.diasCptec, agora);
      pluviometros = [...p.cemaden, ...p.alertaRio];
      final corte = agora.subtract(const Duration(minutes: 59));
      horasSemana = p.horas.where((h) => h.hora.isAfter(corte)).toList();
      chuvaHoraria = horasSemana.take(25).toList();
      horasPassadas = p.horas.where((h) => !h.hora.isAfter(corte)).toList();
    }
    _completarComEstimativa(p, agora);
  }

  /// Usa o Open-Meteo só para o que ficou sem dado oficial: medição atual (sem estação a
  /// até 50 km com medição de até 3 h), vento e previsão.
  void _completarComEstimativa(_Partes p, DateTime agora) {
    estimativaAtual = null;
    ventoEstimado = null;
    previsaoEstimada = false;
    previsaoExtra = [];
    final om = p.estimativa;
    if (om == null) return;
    if (!medicaoOficialValida(medicao, agora)) {
      // O aeroporto ainda pode responder com medição oficial.
      if (p.estacaoConferida && p.aeroportosConferidos) estimativaAtual = om.atual;
    } else if (p.aeroportosConferidos &&
        ventoAeroporto == null &&
        medicao?.ventoKmh == null &&
        om.atual?.ventoKmh != null) {
      ventoEstimado = om.atual;
    }
    if (previsao.isEmpty && p.previsaoConferida && om.dias.isNotEmpty) {
      final hoje = DateTime(agora.year, agora.month, agora.day);
      previsao = om.dias.where((d) => !d.dia.isBefore(hoje)).take(7).toList();
      previsaoEstimada = true;
    }
    if (previsao.isNotEmpty) {
      final ultimo = previsao.last.dia;
      previsaoExtra = om.dias
          .where((d) => DateTime(d.dia.year, d.dia.month, d.dia.day)
              .isAfter(DateTime(ultimo.year, ultimo.month, ultimo.day)))
          .toList();
    }
  }

  /// A busca de METAR por área deixa estações de fora (ex.: Cabo Frio). Por isso:
  /// 1) lista de estações da área; 2) medições dessas estações pelos códigos.
  Future<void> _consultarAeroportos(_Rodada r, Cidade c, _Partes p) async {
    const nome = 'Aeroportos (vento)';
    final area = _areaAeroportos(c.latitude!, c.longitude!);
    final estacoes = await _consultar(r, nome,
        Uri.parse('https://aviationweather.gov/api/data/stationinfo?bbox=$area&format=json'));
    if (!_vale(r)) return;
    var codigos = <String>[];
    try {
      if (estacoes != null) {
        codigos = lerCodigosAeroportos(estacoes.corpo);
        if (codigos.isEmpty) fontes.remove(nome);
      }
    } catch (_) {
      // Lista ilegível: segue sem os aeroportos.
    }
    final boletins = codigos.isEmpty
        ? null
        : await _consultar(
            r,
            nome,
            Uri.parse('https://aviationweather.gov/api/data/metar'
                '?ids=${codigos.join(',')}&format=json'));
    if (!_vale(r)) return;
    p.aeroportos = _ler(r, nome, boletins, lerVentoAeroportos) ?? [];
    p.aeroportosConferidos = true;
    _mostrar(r);
  }

  /// Ondas só existem para cidades do litoral; nas outras o CPTEC responde com erro,
  /// que aqui não conta como fonte com problema.
  Future<void> _consultarOndas(_Rodada r, int id) async {
    const nome = 'CPTEC/INPE ondas';
    RespostaFonte? resposta;
    try {
      resposta = await _http.obter(
        Uri.parse('https://servicos.cptec.inpe.br/XML/cidade/$id/todos/tempos/ondas.xml'),
        codificacao: latin1,
        somenteGuardado: r.guardado,
      );
      if (!resposta.corpo.contains('<previsao>')) resposta = null;
    } catch (_) {
      // Cidade sem mar, ou CPTEC fora do ar.
    }
    if (!_vale(r)) return;
    if (resposta != null && !r.guardado) {
      fontes[nome] = EstadoFonte(obtidoEm: resposta.obtidoEm, doCache: resposta.doCache);
    }
    ondas = _ler(r, nome, resposta, lerOndasCptec) ?? [];
    _mostrar(r);
  }

  /// O CPTEC usa um código próprio; procura pelo nome da cidade (sem enviar mais nada).
  /// Tenta o nome completo e, se não achar, a palavra mais longa do nome
  /// (o CPTEC escreve alguns nomes de outro jeito: "Armação de Búzios").
  Future<int?> _descobrirIdCptec(_Rodada r, Cidade c) async {
    final buscas = {semAcento(c.nome), palavraPrincipal(c.nome)};
    for (final termo in buscas) {
      try {
        final resposta = await _http.obter(
          Uri.https('servicos.cptec.inpe.br', '/XML/listaCidades', {'city': termo}),
          codificacao: latin1,
          somenteGuardado: r.guardado,
        );
        if (!_vale(r)) return null;
        final id = idCptecDaLista(lerListaCidadesCptec(resposta.corpo), c);
        if (id != null) {
          _cidade = c.comIdCptec(id);
          aoCompletarCidade?.call(_cidade);
          return id;
        }
      } catch (_) {
        // Sem o código do CPTEC a previsão usa só o INMET.
      }
      if (!_vale(r)) return null;
    }
    return null;
  }

  Future<RespostaFonte?> _consultar(_Rodada r, String nome, Uri uri,
      {Encoding codificacao = utf8}) async {
    try {
      final resposta =
          await _http.obter(uri, codificacao: codificacao, somenteGuardado: r.guardado);
      if (!_vale(r)) return null;
      if (r.guardado) {
        if (guardadoDe == null || resposta.obtidoEm.isAfter(guardadoDe!)) {
          guardadoDe = resposta.obtidoEm;
        }
      } else {
        fontes[nome] = EstadoFonte(obtidoEm: resposta.obtidoEm, doCache: resposta.doCache);
      }
      return resposta;
    } catch (e) {
      if (_vale(r) && !r.guardado) {
        fontes[nome] = EstadoFonte(obtidoEm: null, doCache: false, erro: '$e');
      }
      return null;
    }
  }

  /// Avisos do INMET pela cópia da OMM, pela mesorregião da cidade. Devolve null se a OMM
  /// também falhar, ou se só houver cópia guardada e o INMET tiver a dele ([semInmet] falso).
  Future<List<Alerta>?> _alertasPelaOmm(_Rodada r, Cidade c, {required bool semInmet}) async {
    final meso = (await Mesorregioes.carregar()).de(c.geocode);
    if (meso == null || !_vale(r)) return null;
    const nome = 'OMM (cópia dos avisos do INMET)';
    final resposta = await _consultar(r, nome, Uri.parse(enderecoAlertasOmm));
    if (resposta == null || (resposta.doCache && !semInmet)) return null;
    return _ler(r, nome, resposta, (s) => lerAlertasOmm(s, meso));
  }

  T? _ler<T>(_Rodada r, String nome, RespostaFonte? resposta, T? Function(String) leitor) {
    if (resposta == null) return null;
    try {
      return leitor(resposta.corpo);
    } catch (e) {
      if (!r.guardado) {
        fontes[nome] = EstadoFonte(
            obtidoEm: resposta.obtidoEm, doCache: resposta.doCache, erro: 'formato inesperado');
      }
      return null;
    }
  }

  /// Pluviômetros com leitura recente, do mais chuvoso para o menos chuvoso.
  List<Pluviometro> pluviometrosRecentes(DateTime agora) {
    final l = pluviometros.where((p) => p.recente(agora)).toList()
      ..sort((a, b) => (b.chuva1h ?? 0).compareTo(a.chuva1h ?? 0));
    return l;
  }
}

/// Para cada dia usa o INMET quando ele cobre o dia; senão, o CPTEC.
/// O índice ultravioleta vem sempre do CPTEC.
List<DiaPrevisao> combinarPrevisoes(
    List<DiaPrevisao> inmet, List<DiaPrevisao> cptec, DateTime agora) {
  final hoje = DateTime(agora.year, agora.month, agora.day);
  final porDia = <DateTime, DiaPrevisao>{};
  for (final d in cptec) {
    porDia[d.dia] = d;
  }
  for (final d in inmet) {
    final doCptec = porDia[d.dia];
    d.uv ??= doCptec?.uv;
    porDia[d.dia] = d;
  }
  final dias = porDia.values.where((d) => !d.dia.isBefore(hoje)).toList()
    ..sort((a, b) => a.dia.compareTo(b.dia));
  return dias.take(7).toList();
}

/// Área de busca de aeroportos em volta do centro da cidade (±0,5°, arredondada a 0,1°).
/// O ponto é o centro do município, o mesmo para todos os moradores.
/// Área de busca de aeroportos em volta do ponto da cidade (±0,5°, arredondada a 0,1°).
/// O ponto é o da sede do município, o mesmo para todos os moradores.
String _areaAeroportos(double lat, double lon) {
  String f(double v) => v.toStringAsFixed(1);
  final la = (lat * 10).round() / 10;
  final lo = (lon * 10).round() / 10;
  return '${f(la - 0.5)},${f(lo - 0.5)},${f(la + 0.5)},${f(lo + 0.5)}';
}

/// Códigos dos aeroportos com boletim METAR na lista de estações
/// (`/api/data/stationinfo?bbox=...`).
List<String> lerCodigosAeroportos(String corpo) {
  final lista = jsonDecode(corpo);
  if (lista is! List) return [];
  return [
    for (final e in lista.whereType<Map<String, dynamic>>())
      if ('${e['siteType']}'.contains('METAR') && '${e['icaoId'] ?? ''}'.isNotEmpty)
        '${e['icaoId']}',
  ];
}

/// Aeroporto mais próximo (até 40 km) com vento medido nas últimas 3 horas.
/// Só é usado quando o INMET não tem vento ou quando a medição do aeroporto é
/// pelo menos 30 minutos mais recente (regra do dado mais atual).
VentoAeroporto? escolherVentoAeroporto(
    List<VentoAeroporto> lista, Medicao? inmet, Cidade c, DateTime agora) {
  if (c.latitude == null || c.longitude == null) return null;
  VentoAeroporto? melhor;
  var menor = double.infinity;
  for (final v in lista) {
    if (v.ventoKmh == null) continue;
    if (agora.difference(v.hora) > const Duration(hours: 3)) continue;
    final d = v.distanciaKm(c.latitude!, c.longitude!);
    if (d > 40 || d >= menor) continue;
    menor = d;
    melhor = v;
  }
  if (melhor == null) return null;
  if (inmet?.ventoKmh == null) return melhor;
  return melhor.hora.isAfter(inmet!.hora.add(const Duration(minutes: 30))) ? melhor : null;
}

/// Aeroporto mais próximo (até 40 km) com nuvens informadas no boletim das últimas 3 horas.
VentoAeroporto? escolherCeuAeroporto(List<VentoAeroporto> lista, Cidade c, DateTime agora) {
  if (c.latitude == null || c.longitude == null) return null;
  VentoAeroporto? melhor;
  var menor = double.infinity;
  for (final v in lista) {
    if (v.cobertura == null) continue;
    if (agora.difference(v.hora) > const Duration(hours: 3)) continue;
    final d = v.distanciaKm(c.latitude!, c.longitude!);
    if (d > 40 || d >= menor) continue;
    menor = d;
    melhor = v;
  }
  return melhor;
}

/// Medição oficial que representa a cidade: com temperatura, estação a até 50 km
/// e medida há no máximo 3 horas.
bool medicaoOficialValida(Medicao? m, DateTime agora) =>
    m != null &&
    m.temperatura != null &&
    (m.distanciaKm == null || m.distanciaKm! <= 50) &&
    agora.difference(m.hora) <= const Duration(hours: 3);

/// Centro do município arredondado a 0,01° (cerca de 1 km), igual para todos os moradores.
Uri _enderecoOpenMeteo(double lat, double lon) => Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': lat.toStringAsFixed(2),
      'longitude': lon.toStringAsFixed(2),
      'current': 'temperature_2m,relative_humidity_2m,apparent_temperature,precipitation,'
          'pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,dew_point_2m,visibility',
      'daily': 'weather_code,temperature_2m_max,temperature_2m_min,'
          'precipitation_probability_max,uv_index_max',
      'timezone': 'America/Sao_Paulo',
      'forecast_days': '16',
      'wind_speed_unit': 'kmh',
    });

/// Estação local (hoje só a UNIFEI, em Itajubá) no lugar da estação do INMET quando estiver
/// no ar, com temperatura medida há até 3 horas e não mais antiga que a do INMET.
Medicao? escolherEstacaoLocal(Medicao? local, Medicao? inmet, Cidade c, DateTime agora) {
  if (local == null || local.temperatura == null) return null;
  if (agora.difference(local.hora) > const Duration(hours: 3)) return null;
  if (inmet != null &&
      medicaoOficialValida(inmet, agora) &&
      local.hora.isBefore(inmet.hora.subtract(const Duration(minutes: 30)))) {
    return null;
  }
  if (c.latitude == null || c.longitude == null) return local;
  return comDistanciaDe(local, c.latitude!, c.longitude!);
}


const _palavrasLigacao = {'de', 'da', 'do', 'das', 'dos', 'd', 'e'};

/// Nome sem acentos, hífens, apóstrofos e palavras de ligação, para comparar grafias
/// diferentes ("Armação dos Búzios" e "Armação de Búzios", "Pingo-d'Água" e "Pingo d'Água").
String nomeComparavel(String s) => semAcento(s)
    .replaceAll(RegExp(r"[-'’]"), ' ')
    .split(RegExp(r'\s+'))
    .where((p) => p.isNotEmpty && !_palavrasLigacao.contains(p))
    .join(' ');

/// A palavra mais longa do nome, usada como segunda tentativa de busca.
String palavraPrincipal(String s) {
  final palavras = nomeComparavel(s).split(' ');
  palavras.sort((a, b) => b.length.compareTo(a.length));
  return palavras.first;
}

/// Código do CPTEC da cidade na lista "nome|UF" → código.
int? idCptecDaLista(Map<String, int> lista, Cidade c) {
  final alvo = nomeComparavel(c.nome);
  for (final e in lista.entries) {
    final [nome, uf] = e.key.split('|');
    if (uf == c.uf && nomeComparavel(nome) == alvo) return e.value;
  }
  return null;
}

/// Próximas 24 horas (temperatura, chuva, UV), em UTC (o app converte para a hora local).
Uri _enderecoChuvaHoraria(double lat, double lon) =>
    Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': lat.toStringAsFixed(2),
      'longitude': lon.toStringAsFixed(2),
      'hourly': 'temperature_2m,apparent_temperature,precipitation_probability,precipitation,'
          'weather_code,uv_index,is_day,wind_speed_10m,cape',
      // 7 dias à frente (rotinas de atividades); as telas usam as primeiras 25 horas.
      'forecast_hours': '169',
      'past_hours': '25',
      'minutely_15': 'precipitation,snowfall,weather_code',
      'forecast_minutely_15': '8',
      'timezone': 'GMT',
    });
