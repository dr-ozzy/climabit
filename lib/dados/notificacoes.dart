import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../util/formatos.dart';
import 'canada.dart';
import 'cidade.dart';
import 'fontes.dart';
import 'preferencias.dart';
import 'widget_tela.dart';

const _tarefa = 'verificar_alertas';
const _vistos = 'alertas_vistos';
const _chuvaAvisada = 'chuva_avisada';
const _resumoEnviado = 'resumo_noite_enviado';

final _plugin = FlutterLocalNotificationsPlugin();

/// Número fixo da notificação de alertas (uma só para todos os alertas da cidade).
const _idAlerta = 7100;

/// Versões antigas criavam uma notificação por alerta; apaga as que sobraram na tela.
Future<void> _apagarNotificacoesAntigasDeAlerta() async {
  try {
    for (final n in await _plugin.getActiveNotifications()) {
      if (n.channelId == 'alertas_oficiais' && n.id != null && n.id != _idAlerta) {
        await _plugin.cancel(id: n.id!, tag: n.tag);
      }
    }
  } catch (_) {
    // Sem acesso à lista (Android antigo): as antigas somem quando o usuário tocar nelas.
  }
}

/// Título e texto da notificação de alertas: "Tempestade em Niterói" e
/// "Perigo · hoje até 23:59". Eventos repetidos aparecem uma vez; o nível é o mais alto.
(String, String) textoNotificacaoAlerta(List<Alerta> alertas, String cidade, DateTime agora) {
  final ordem = [...alertas]..sort((a, b) => nivelDoAlerta(b).compareTo(nivelDoAlerta(a)));
  final eventos = <String>[];
  for (final a in ordem) {
    final e = a.descricao.trim().toLowerCase();
    if (e.isNotEmpty && !eventos.contains(e)) eventos.add(e);
  }
  var nomes = eventos.length <= 1
      ? (eventos.isEmpty ? 'alerta' : eventos.first)
      : '${eventos.sublist(0, eventos.length - 1).join(', ')} e ${eventos.last}';
  nomes = nomes[0].toUpperCase() + nomes.substring(1);
  final nivel = ['Perigo potencial', 'Perigo', 'Grande perigo'][nivelDoAlerta(ordem.first)];
  final ativos = alertas.where((a) => a.ativo(agora)).toList();
  final String quandoTexto;
  if (ativos.isNotEmpty) {
    final fim = ativos.map((a) => a.fim).reduce((a, b) => b.isAfter(a) ? b : a);
    quandoTexto = 'até ${diaCurto(fim, agora)} ${hora(fim)}'.replaceFirst('até hoje', 'hoje até');
  } else {
    final ini = alertas.map((a) => a.inicio).reduce((a, b) => b.isBefore(a) ? b : a);
    quandoTexto = 'começa ${diaCurto(ini, agora)} às ${hora(ini)}';
  }
  return ('$nomes em $cidade', '$nivel · $quandoTexto');
}

/// "hoje", "amanhã" ou "3/12".
String diaCurto(DateTime t, DateTime agora) {
  final d = DateTime(t.year, t.month, t.day).difference(DateTime(agora.year, agora.month, agora.day)).inDays;
  if (d == 0) return 'hoje';
  if (d == 1) return 'amanhã';
  return '${t.day}/${t.month}';
}

/// Ponto de entrada da tarefa em segundo plano (roda sem o app aberto).
@pragma('vm:entry-point')
void despachante() {
  Workmanager().executeTask((tarefa, dados) async {
    try {
      await initializeDateFormatting('pt_BR');
      if (tarefa == tarefaWidget) {
        await atualizarWidgetsEmSegundoPlano();
      } else {
        // Alertas e chuva chegando: uma falha numa não impede a outra.
        var ok = true;
        try {
          await verificarAlertas();
        } catch (_) {
          ok = false;
        }
        try {
          await verificarChuva();
        } catch (_) {
          ok = false;
        }
        try {
          await verificarResumoNoite();
        } catch (_) {
          ok = false;
        }
        return ok;
      }
      return true;
    } catch (_) {
      return false; // o Android tenta de novo mais tarde
    }
  });
}

class Notificacoes {
  static Future<void> iniciar() async {
    await _iniciarPlugin();
    await Workmanager().initialize(despachante);
  }

  /// Pede a permissão de notificação (Android 13 ou mais novo). Devolve se foi concedida.
  static Future<bool> pedirPermissao() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.requestNotificationsPermission() ?? true;
  }

  static Future<void> agendar(int intervaloMin) => Workmanager().registerPeriodicTask(
        _tarefa,
        _tarefa,
        frequency: Duration(minutes: intervaloMin),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      );

  static Future<void> cancelar() => Workmanager().cancelByUniqueName(_tarefa);

  /// Uma verificação logo agora (ao ligar os avisos ou trocar a cidade dos avisos).
  static Future<void> verificarAgora() => Workmanager().registerOneOffTask(
        '${_tarefa}_agora',
        _tarefa,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingWorkPolicy.replace,
      );

  /// Marca alertas como já vistos (o usuário já está vendo no app).
  static Future<void> marcarVistos(Iterable<Alerta> alertas) async {
    final p = await SharedPreferences.getInstance();
    final vistos = {...?p.getStringList(_vistos), ...alertas.map((a) => a.id)};
    await p.setStringList(_vistos, vistos.toList());
  }
}

Future<void> _iniciarPlugin() => _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notificacao'),
      ),
    );

/// Consulta os alertas do INMET para a cidade dos avisos e notifica os novos.
Future<void> verificarAlertas() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await Preferencias.carregar();
  if (!prefs.avisosLigados) return;
  final cidade = prefs.cidadeDosAvisos;
  // Brasil: avisos do INMET. Canadá: avisos do serviço oficial de lá (ECCC).
  final r = await http.get(
    cidade.noCanada
        ? enderecoCanada(cidade.idEccc!)
        : Uri.parse('https://apiprevmet3.inmet.gov.br/avisos/ativos'),
    headers: {'User-Agent': 'ClimaBit/1.17 (Android)'},
  ).timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) throw Exception('fonte ${r.statusCode}');

  final agora = DateTime.now();
  final corpo = utf8.decode(r.bodyBytes, allowMalformed: true);
  final alertas = (cidade.noCanada ? lerCanada(corpo).alertas : lerAlertasInmet(corpo, cidade.geocode))
      .where((a) => a.fim.isAfter(agora))
      .toList();

  final sp = await SharedPreferences.getInstance();
  final vistos = sp.getStringList(_vistos)?.toSet() ?? {};
  // Abaixo do nível escolhido: conta como visto, sem avisar. No horário de silêncio só o
  // vermelho avisa; os outros ficam para depois (não entram em "vistos").
  final quieto = emSilencio(prefs.silencio, agora);
  final novos = <Alerta>[];
  for (final a in alertas.where((a) => !vistos.contains(a.id))) {
    final nivel = nivelDoAlerta(a);
    if (nivel < prefs.nivelMinimoAlerta) {
      vistos.add(a.id);
    } else if (!quieto || nivel >= 2) {
      novos.add(a);
    }
  }
  // Uma notificação só, curta (pedido do usuário em 2026-12-01): "Tempestade em Niterói" /
  // "Perigo · hoje até 23:59". Junta alertas repetidos e eventos diferentes, mostra o nível
  // mais alto e some sozinha quando os alertas vencem.
  final valendo = alertas.where((a) => nivelDoAlerta(a) >= prefs.nivelMinimoAlerta).toList();
  await _iniciarPlugin();
  await _apagarNotificacoesAntigasDeAlerta();
  if (valendo.isEmpty) {
    await _plugin.cancel(id: _idAlerta);
  } else if (novos.isNotEmpty) {
    final (titulo, texto) = textoNotificacaoAlerta(valendo, cidade.nome, agora);
    final maior = valendo.reduce((a, b) => nivelDoAlerta(b) > nivelDoAlerta(a) ? b : a);
    await _plugin.cancel(id: _idAlerta);
    await _plugin.show(
      id: _idAlerta,
      title: titulo,
      body: texto,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'alertas_oficiais',
          'Alertas oficiais',
          channelDescription: 'Alertas meteorológicos oficiais (INMET; no Canadá, ECCC) para a cidade escolhida',
          importance: Importance.high,
          priority: Priority.high,
          icon: 'ic_notif_alerta',
          color: corAlerta(maior.cor),
          timeoutAfter: valendo
              .map((a) => a.fim)
              .reduce((a, b) => b.isAfter(a) ? b : a)
              .difference(agora)
              .inMilliseconds,
        ),
      ),
    );
  }
  // Guarda só os alertas ainda válidos, para a lista não crescer sem fim.
  await sp.setStringList(_vistos, {
    ...alertas.map((a) => a.id).where(vistos.contains),
    ...novos.map((a) => a.id),
  }.toList());
}


// ---------------------------------------------------------------------------
// Resumo do dia seguinte, à noite
// ---------------------------------------------------------------------------

/// Texto curto da previsão de um dia: "Chuva à tarde · máx. 31° mín. 22° · chuva 70 %".
String textoResumoDia(DiaPrevisao d) => [
      if (d.resumo.isNotEmpty) d.resumo,
      if (d.maxima != null || d.minima != null)
        [
          if (d.maxima != null) 'máx. ${d.maxima}°',
          if (d.minima != null) 'mín. ${d.minima}°',
        ].join(' '),
      if (d.probabilidadeChuva != null) 'chuva ${d.probabilidadeChuva} %',
    ].join(' · ');

/// Entre 19h e 23h, uma vez por dia, notifica a previsão de amanhã da cidade dos avisos.
Future<void> verificarResumoNoite() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await Preferencias.carregar();
  if (!prefs.resumoNoite) return;
  final agora = DateTime.now();
  if (agora.hour < 19 || agora.hour >= 23) return;
  if (emSilencio(prefs.silencio, agora)) return;
  final hoje = '${agora.year}-${agora.month}-${agora.day}';
  final sp = await SharedPreferences.getInstance();
  if (sp.getString(_resumoEnviado) == hoje) return;
  final cidade = prefs.cidadeDosAvisos;
  final r = await http.get(
    cidade.noCanada
        ? enderecoCanada(cidade.idEccc!)
        : Uri.parse('https://apiprevmet3.inmet.gov.br/previsao/${cidade.geocode}'),
    headers: {'User-Agent': 'ClimaBit/1.27 (Android)'},
  ).timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) throw Exception('fonte ${r.statusCode}');
  final corpo = utf8.decode(r.bodyBytes, allowMalformed: true);
  final dias = cidade.noCanada ? lerCanada(corpo).dias : lerPrevisaoInmet(corpo, cidade.geocode);
  final amanha = DateTime(agora.year, agora.month, agora.day + 1);
  final d = dias.where((x) =>
      x.dia.year == amanha.year && x.dia.month == amanha.month && x.dia.day == amanha.day);
  if (d.isEmpty) return;
  final texto = textoResumoDia(d.first);
  await _iniciarPlugin();
  await _plugin.show(
    id: 7300,
    title: 'Amanhã em ${cidade.nome}',
    body: texto,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'resumo_noite',
        'Resumo do dia seguinte',
        channelDescription: 'Previsão de amanhã, à noite (opcional)',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        icon: 'ic_notif_chuva',
        styleInformation: BigTextStyleInformation(texto),
      ),
    ),
  );
  await sp.setString(_resumoEnviado, hoje);
}

// ---------------------------------------------------------------------------
// Chuva chegando (estimativa de 15 em 15 minutos do Open-Meteo)
// ---------------------------------------------------------------------------

/// Precipitação mínima em 15 minutos para contar como chuva (0,2 mm ≈ 0,8 mm/h).
const limiarChuva15 = 0.2;

/// Chuva moderada ou mais forte (2,5 mm/h) em 15 minutos.
const limiarModerada15 = 0.625;

/// Nível do alerta pela cor oficial: 0 = amarelo, 1 = laranja, 2 = vermelho.
int nivelDoAlerta(Alerta a) {
  final s = a.severidade.toLowerCase();
  if (s.contains('grande perigo') || s.contains('extrem')) return 2;
  final hex = a.cor.replaceAll('#', '');
  final verde = hex.length >= 6 ? int.tryParse(hex.substring(2, 4), radix: 16) : null;
  if (verde != null) {
    if (verde >= 200) return 0;
    if (verde >= 60) return 1;
    return 2;
  }
  return s.contains('perigo') && !s.contains('potencial') ? 1 : 0;
}

/// Está dentro do horário de silêncio? (de [s].$1 h até [s].$2 h, podendo virar a noite).
bool emSilencio((int, int)? s, DateTime agora) {
  if (s == null) return false;
  final (ini, fim) = s;
  final h = agora.hour;
  if (ini == fim) return false;
  return ini < fim ? (h >= ini && h < fim) : (h >= ini || h < fim);
}

/// O que avisar: quando começa, o tipo e a intensidade.
class AvisoChuva {
  const AvisoChuva({
    required this.inicio,
    required this.verbo,
    required this.descricao,
    required this.agora,
  });

  /// Início do primeiro intervalo de 15 minutos com chuva.
  final DateTime inicio;

  /// "chover", "garoar", "nevar", "chover com trovoada".
  final String verbo;

  /// "chuva fraca", "garoa", "neve moderada"...
  final String descricao;

  /// A chuva já está no intervalo atual.
  final bool agora;

  String titulo(String cidade) => agora
      ? 'Começou a $verbo em $cidade'
      : 'Deve começar a $verbo por volta das ${hora(inicio)}';
}

/// Primeiro intervalo com chuva nas próximas 2 horas, ou nulo.
AvisoChuva? avisoDeChuva(List<Faixa15> faixas, DateTime agora,
    {double limiar15 = limiarChuva15}) {
  final limite = agora.add(const Duration(hours: 2));
  for (final f in faixas) {
    final fim = f.inicio.add(const Duration(minutes: 15));
    if (!fim.isAfter(agora) || !f.inicio.isBefore(limite)) continue;
    final mm = f.milimetros ?? 0;
    if (mm < limiar15) continue;
    final c = f.codigo ?? 0;
    final porHora = mm * 4;
    final intensidade = porHora < 2.5 ? 'fraca' : (porHora < 10 ? 'moderada' : 'forte');
    final (String verbo, String descricao) = switch (c) {
      >= 95 && <= 99 => ('chover com trovoada', 'chuva $intensidade com trovoada'),
      (>= 71 && <= 77) || 85 || 86 => ('nevar', 'neve $intensidade'),
      >= 51 && <= 57 => ('garoar', 'garoa'),
      _ when (f.neve ?? 0) > 0 => ('nevar', 'neve $intensidade'),
      _ => ('chover', 'chuva $intensidade'),
    };
    return AvisoChuva(
      inicio: f.inicio,
      verbo: verbo,
      descricao: descricao,
      agora: !f.inicio.isAfter(agora),
    );
  }
  return null;
}

/// O mesmo episódio de chuva já avisado (guardado = "código da cidade|início em ms")?
/// Mesmo episódio: início previsto até 90 min do avisado, ou chuva em curso depois do
/// início avisado.
bool mesmoEpisodioDeChuva(AvisoChuva a, String? guardado, int cidade, DateTime agora) {
  if (guardado == null) return false;
  final partes = guardado.split('|');
  if (partes.length != 2 || partes[0] != '$cidade') return false;
  final ms = int.tryParse(partes[1]);
  if (ms == null) return false;
  final anterior = DateTime.fromMillisecondsSinceEpoch(ms);
  if (a.inicio.difference(anterior).abs() <= const Duration(minutes: 90)) return true;
  return a.agora && !anterior.isAfter(agora);
}

/// Consulta a previsão de 15 em 15 minutos da cidade dos avisos e avisa uma vez por
/// episódio quando a chuva for começar nas próximas 2 horas.
Future<void> verificarChuva() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await Preferencias.carregar();
  if (!prefs.avisoChuva) return;
  final cidade = prefs.cidadeDosAvisos;
  if (cidade.latitude == null || cidade.longitude == null) return;
  final r = await http.get(Uri.https('api.open-meteo.com', '/v1/forecast', {
    'latitude': cidade.latitude!.toStringAsFixed(2),
    'longitude': cidade.longitude!.toStringAsFixed(2),
    'minutely_15': 'precipitation,snowfall,weather_code',
    'forecast_minutely_15': '10',
    'timezone': 'GMT',
  })).timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) throw Exception('Open-Meteo ${r.statusCode}');

  final agora = DateTime.now();
  final faixas = lerChuva15min(r.body);
  final aviso = avisoDeChuva(faixas, agora,
      limiar15: prefs.chuvaSoModerada ? limiarModerada15 : limiarChuva15);
  final sp = await SharedPreferences.getInstance();
  // Horário de silêncio: não avisa nem marca o episódio (pode avisar depois, se ainda vier).
  if (aviso != null && emSilencio(prefs.silencio, agora)) return;
  if (aviso == null) {
    // Sem chuva nas próximas 2 horas: o próximo episódio pode ser avisado.
    await sp.remove(_chuvaAvisada);
    return;
  }
  if (mesmoEpisodioDeChuva(aviso, sp.getString(_chuvaAvisada), cidade.geocode, agora)) return;

  await _mostrarAvisoChuva(aviso, faixas, cidade, agora);
  await sp.setString(_chuvaAvisada, '${cidade.geocode}|${aviso.inicio.millisecondsSinceEpoch}');
}

String _maiuscula(String t) => t.isEmpty ? t : '${t[0].toUpperCase()}${t.substring(1)}';

Future<void> _mostrarAvisoChuva(
    AvisoChuva aviso, List<Faixa15> faixas, Cidade cidade, DateTime agora,
    {bool exemplo = false}) async {
  await _iniciarPlugin();
  await _plugin.show(
    id: exemplo ? 900002 : 900001,
    // Curta e direta: "☔ Niterói" e uma linha com o horário.
    title: exemplo ? '☔ Exemplo · ${cidade.nome}' : '☔ ${cidade.nome}',
    body: linhaChuva(aviso, faixas),
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'chuva_chegando',
        'Chuva chegando',
        channelDescription: 'Aviso quando a chuva, garoa ou neve for começar nas próximas 2 horas',
        importance: Importance.high,
        priority: Priority.high,
        icon: 'ic_notif_chuva',
        color: const Color(0xFF1E6FB8),
        // Ao abrir a notificação, a mesma linha aparece inteira (sem texto extra).
        styleInformation: BigTextStyleInformation(linhaChuva(aviso, faixas)),
      ),
    ),
  );
}

/// Aviso de exemplo (botão em Ajustes): mostra como fica o aviso de chuva e confirma que
/// as notificações chegam. O texto diz que é exemplo.
Future<void> mostrarAvisoExemplo(Cidade cidade) async {
  final agora = DateTime.now();
  final base = DateTime(agora.year, agora.month, agora.day, agora.hour, agora.minute ~/ 15 * 15)
      .add(const Duration(minutes: 30));
  final mm = [0.3, 0.6, 1.4, 0.8, 0.4, 0.1];
  final faixas = [
    for (var i = 0; i < mm.length; i++)
      Faixa15(inicio: base.add(Duration(minutes: 15 * i)), milimetros: mm[i], codigo: 61),
  ];
  final aviso = avisoDeChuva(faixas, agora)!;
  await _mostrarAvisoChuva(aviso, faixas, cidade, agora, exemplo: true);
}

/// Cor do alerta (amarelo, laranja ou vermelho) para o ícone e o nome do app na notificação.
Color corAlerta(String cor) {
  final c = cor.toLowerCase();
  if (c.contains('verm') || c.contains('red') || c.contains('#ff0000')) return const Color(0xFFD32F2F);
  if (c.contains('lara') || c.contains('orange') || c.contains('#ff8c00')) return const Color(0xFFEF6C00);
  return const Color(0xFFF9A825);
}

/// Intensidade pela chuva em 15 minutos: 0 = fraca, 1 = moderada, 2 = forte.
int _nivelChuva(double mm15) => mm15 * 4 < 2.5 ? 0 : (mm15 * 4 < 10 ? 1 : 2);

/// Linha única do aviso de chuva. Exemplos:
/// "Chuva moderada agora, até umas 07:15."
/// "Chuva fraca das 13:55 às 14:10."
/// "Chuva fraca a partir das 13:55, por mais de 2 horas. Aumenta para forte às 14:30."
/// O "Aumenta para…" só aparece quando a chuva fica mais intensa do que no começo.
String linhaChuva(AvisoChuva aviso, List<Faixa15> faixas) {
  final depois = faixas.where((f) => !f.inicio.isBefore(aviso.inicio)).toList();
  Faixa15? pico;
  DateTime? para;
  for (final f in depois) {
    final mm = f.milimetros ?? 0;
    if (mm < limiarChuva15) {
      para = f.inicio;
      break;
    }
    if (pico == null || mm > (pico.milimetros ?? 0)) pico = f;
  }
  final desc = _maiuscula(aviso.descricao);
  var t = aviso.agora
      ? (para == null ? '$desc agora, por mais de 2 horas.' : '$desc agora, até umas ${hora(para)}.')
      : (para == null
          ? '$desc a partir das ${hora(aviso.inicio)}, por mais de 2 horas.'
          : '$desc das ${hora(aviso.inicio)} às ${hora(para)}.');
  if (pico != null && depois.isNotEmpty) {
    final inicial = _nivelChuva(depois.first.milimetros ?? 0);
    final maximo = _nivelChuva(pico.milimetros ?? 0);
    if (maximo > inicial) {
      t += ' Aumenta para ${maximo == 2 ? 'forte' : 'moderada'} às ${hora(pico.inicio)}.';
    }
  }
  return t;
}
