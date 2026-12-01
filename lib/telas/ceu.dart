import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;

import 'package:material_ui/material_ui.dart';

import '../dados/fontes.dart';

/// Como está o céu agora, para escolher o fundo do topo da tela inicial.
enum EstadoCeu { limpo, parcial, nublado, chuva, trovoada }

/// Céu de agora. Chuva: medição da última hora ou tempo presente do aeroporto.
/// Nuvens, nesta ordem: nuvens observadas no aeroporto mais próximo (METAR), código do
/// modelo para a hora atual (Open-Meteo) e, por último, o texto da previsão do período.
/// O texto da previsão do INMET fala do período inteiro ("muitas nuvens com pancadas")
/// e deixava o céu cinzento em dia de sol; por isso fica só como reserva.
///
/// [observado]: o resumo é a condição observada agora (Canadá), não uma previsão; então
/// "chuva" no texto quer dizer que está chovendo, e o texto vale mais que o resto.
EstadoCeu estadoCeu({
  required String? resumoPeriodo,
  required double? chuvaUltimaHora,
  bool observado = false,
  int? coberturaAeroporto,
  String tempoAeroporto = '',
  int? codigoModelo,
}) {
  final r = (resumoPeriodo ?? '').toLowerCase();
  // Tempo presente do METAR: chuva, garoa, pancada ou trovoada no aeroporto (não "VC",
  // que é nas vizinhanças).
  final wx = tempoAeroporto.toUpperCase().split(' ').where((t) => !t.startsWith('VC'));
  final trovoadaAeroporto = wx.any((t) => t.contains('TS'));
  final chuvaAeroporto =
      wx.any((t) => t.contains('RA') || t.contains('DZ') || t.contains('SH')) || trovoadaAeroporto;
  final chovendo = (chuvaUltimaHora ?? 0) >= 0.2 ||
      chuvaAeroporto ||
      (observado &&
          (r.contains('chuv') || r.contains('garoa') || r.contains('pancada') ||
              r.contains('trovo')));
  if (chovendo) {
    return trovoadaAeroporto || r.contains('trovo') || r.contains('tempest')
        ? EstadoCeu.trovoada
        : EstadoCeu.chuva;
  }
  if (!observado) {
    if (coberturaAeroporto != null) {
      return switch (coberturaAeroporto) {
        <= 1 => EstadoCeu.limpo,
        2 => EstadoCeu.parcial,
        _ => EstadoCeu.nublado,
      };
    }
    if (codigoModelo != null) {
      return switch (codigoModelo) {
        0 || 1 => EstadoCeu.limpo,
        2 => EstadoCeu.parcial,
        _ => EstadoCeu.nublado,
      };
    }
  }
  if (r.contains('encoberto') || r.contains('muitas nuvens') ||
      (r.contains('nublado') && !r.contains('parcial'))) {
    return EstadoCeu.nublado;
  }
  if (r.contains('claro') || (r.contains('sol') && !r.contains('nuve'))) return EstadoCeu.limpo;
  return EstadoCeu.parcial;
}

/// Código do modelo (WMO) para a hora atual na previsão de hora em hora, ou nulo.
int? codigoDaHora(List<HoraChuva> horas, DateTime agora) {
  for (final h in horas) {
    if (!h.hora.isAfter(agora) && agora.difference(h.hora) < const Duration(hours: 1)) {
      return h.codigo;
    }
  }
  return null;
}

String nomeCeu(EstadoCeu e, bool noite) => switch (e) {
      EstadoCeu.limpo => noite ? 'Céu limpo' : 'Ensolarado',
      EstadoCeu.parcial => 'Parcialmente nublado',
      EstadoCeu.nublado => 'Nublado',
      EstadoCeu.chuva => 'Chovendo',
      EstadoCeu.trovoada => 'Chuva com trovoada',
    };

/// Cenário da paisagem, conforme o tipo de dia.
enum Paisagem {
  /// Morros com mar ou campo (dias comuns).
  morros,

  /// Dia bom: campo aberto, caminho de terra e torre de pedra.
  campo,

  /// Calor forte (35 a 39 °C): cidade de barro no deserto, com oásis e palmeiras.
  deserto,

  /// Calor extremo (acima de 39 °C): vulcão e pedras com lava.
  vulcao,

  /// Chuva forte ou trovoada: mar agitado (barco de pesca de dia, farol à noite).
  farol,

  /// Chuva fraca ou moderada: rua da cidade com pessoas de guarda-chuva aberto.
  cidade,

  /// Nevando agora: aldeia nas montanhas nevadas.
  neve,
}

/// true quando o texto do tempo diz que está nevando ("Neve fraca", "Chuva e neve").
/// "Possibilidade de neve" e geada não contam: só neve caindo de fato. Frio sozinho também
/// não conta (a neve aparecia em dias frios sem nevar).
bool estaNevando(String? resumo) {
  final r = (resumo ?? '').toLowerCase();
  if (!r.contains('neve')) return false;
  return !RegExp(r'possibilidade|chance|risco|pode |poss[ií]ve').hasMatch(r);
}

/// 23, 24 e 25 de dezembro: o trenó com renas aparece no céu (pedido do usuário).
bool ehNatal(DateTime d) => d.month == 12 && d.day >= 23 && d.day <= 25;

/// Escolhe o cenário. Ordem: nevando, calor, chuva forte, dia bom; senão, morros.
Paisagem escolherPaisagem({
  required EstadoCeu estado,
  required double? temperatura,
  required double? sensacao,
  required double? chuvaUltimaHora,
  required String? resumo,
  required bool litoral,
}) {
  if (estaNevando(resumo)) return Paisagem.neve;
  // Vulcão só no calor extremo: temperatura ou sensação acima de 39 °C (pedido do usuário;
  // com 35 °C ele aparecia demais no verão do Rio).
  final calor = [temperatura, sensacao].whereType<double>().fold<double?>(
      null, (m, v) => m == null || v > m ? v : m);
  final semChuva = estado != EstadoCeu.chuva && estado != EstadoCeu.trovoada;
  if (calor != null && calor > 39 && semChuva) return Paisagem.vulcao;
  // Entre 35 e 39 °C: cidade no deserto (quente, mas não tanto quanto o vulcão).
  if (calor != null && calor >= 35 && semChuva) return Paisagem.deserto;
  // Mar agitado só em cidade do litoral; longe do mar, chuva forte também mostra a cidade
  // com guarda-chuvas (pedido do usuário em 2026-12-01).
  final chuvaForte = (chuvaUltimaHora ?? 0) >= 5 || estado == EstadoCeu.trovoada;
  if (chuvaForte && litoral) return Paisagem.farol;
  if (chuvaForte || estado == EstadoCeu.chuva) return Paisagem.cidade;
  if (estado == EstadoCeu.limpo || estado == EstadoCeu.parcial) return Paisagem.campo;
  return Paisagem.morros;
}

/// Resumo do período atual (manhã até 12 h, tarde até 18 h, noite depois).
String? resumoDoPeriodo(DiaPrevisao? hoje, DateTime agora) {
  if (hoje == null) return null;
  // Condição observada agora (Canadá), quando houver.
  for (final p in hoje.periodos) {
    if (p.nome == 'Agora') return p.resumo;
  }
  final nome = agora.hour < 12 ? 'Manhã' : (agora.hour < 18 ? 'Tarde' : 'Noite');
  for (final p in hoje.periodos) {
    if (p.nome == nome) return p.resumo;
  }
  return hoje.resumo;
}

/// Topo da tela inicial: céu em pixel art (estilo 16 bits), animado, conforme o tempo e a
/// hora, com a temperatura por cima.
class TopoCeu extends StatefulWidget {
  const TopoCeu({
    super.key,
    required this.estado,
    required this.noite,
    required this.temperatura,
    this.alturaSol,
    this.litoral = false,
    this.paisagem = Paisagem.morros,
    this.sensacao,
    this.maxima,
    this.minima,
    this.idadeLua,
    this.estimativa = false,
    this.natal,
  });

  final EstadoCeu estado;
  final bool noite;

  /// Trenó do Papai Noel no céu. Nulo = automático (23, 24 e 25 de dezembro).
  final bool? natal;

  /// Altura do sol no céu em graus (nulo sem coordenadas da cidade).
  final double? alturaSol;

  /// Cidade no litoral: mostra mar na frente dos morros; senão, campo.
  final bool litoral;
  final Paisagem paisagem;
  final double? temperatura;
  final double? sensacao;
  final int? maxima;
  final int? minima;
  final double? idadeLua;
  final bool estimativa;

  @override
  State<TopoCeu> createState() => _TopoCeuState();
}

class _TopoCeuState extends State<TopoCeu> with SingleTickerProviderStateMixin {
  /// Quadro da animação (12 por segundo, como nos jogos antigos).
  final _quadro = ValueNotifier<int>(0);
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((passado) {
      final q = passado.inMilliseconds ~/ 83;
      if (q != _quadro.value) _quadro.value = q;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final semAnimacao = MediaQuery.of(context).disableAnimations;
    if (semAnimacao && _ticker.isActive) _ticker.stop();
    if (!semAnimacao && !_ticker.isActive) _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _quadro.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    const branco = Colors.white;
    // Sombra leve e difusa (o contorno grosso ficou pesado demais, pedido do usuário).
    // A legibilidade vem do escurecimento suave atrás do texto (ver o Stack abaixo).
    const sombra = [
      Shadow(offset: Offset(0, 1), blurRadius: 6, color: Color(0x66000000)),
    ];
    const brancoSuave = Color(0xE6FFFFFF);
    final tema = Theme.of(context).textTheme;
    // Parte inteira grande; ",5°" pequeno no alto, para o decimal não chamar atenção
    // (sugestão de um testador, aprovada pelo usuário).
    final partes = w.temperatura?.toStringAsFixed(1).split('.');
    final tempInteira = partes == null ? '–' : partes[0];
    final tempDecimal = partes == null ? '' : ',${partes[1]}°';
    final maxMin =
        w.maxima != null && w.minima != null ? 'Máx. ${w.maxima}° · Mín. ${w.minima}°' : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: 150,
          child: Stack(children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: PintorCeuPixel(
                    estado: w.estado,
                    noite: w.noite,
                    alturaSol: w.alturaSol,
                    litoral: w.litoral,
                    paisagem: w.paisagem,
                    idadeLua: w.idadeLua,
                    quadro: _quadro,
                    natal: w.natal ?? ehNatal(DateTime.now()),
                  ),
                ),
              ),
            ),
            // Escurecimento suave da esquerda para a direita, atrás do texto.
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [Color(0x59000000), Color(0x00000000)],
                    stops: [0.0, 0.75],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              top: 14,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (w.estimativa)
                  Text('Estimativa (sem estação oficial perto)',
                      style: tema.labelMedium?.copyWith(color: brancoSuave, shadows: sombra)),
                // O decimal fica na mesma linha de base do número grande (pedido do usuário).
                Text.rich(TextSpan(children: [
                  TextSpan(
                      text: tempInteira,
                      style: tema.displayLarge?.copyWith(
                          color: branco,
                          fontWeight: FontWeight.w300,
                          letterSpacing: -1,
                          shadows: sombra,
                          height: 1.05)),
                  if (tempDecimal.isNotEmpty)
                    TextSpan(
                        text: tempDecimal,
                        style: tema.titleLarge?.copyWith(
                            color: brancoSuave,
                            fontWeight: FontWeight.w400,
                            shadows: sombra)),
                ])),
                if (w.sensacao != null)
                  Text('Sensação térmica ${w.sensacao!.round()}°',
                      style: tema.bodyLarge?.copyWith(
                          color: brancoSuave, fontWeight: FontWeight.w400, shadows: sombra)),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: nomeCeu(w.estado, w.noite),
                        style: tema.titleMedium?.copyWith(
                            color: branco, fontWeight: FontWeight.w500, shadows: sombra)),
                    if (maxMin != null)
                      TextSpan(
                          text: '  ·  $maxMin',
                          style: tema.bodyMedium?.copyWith(
                              color: brancoSuave, fontWeight: FontWeight.w400, shadows: sombra)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Paleta de uma cena.
class _Paleta {
  const _Paleta({
    required this.ceu,
    required this.nuvem,
    required this.morroFundo,
    required this.morroFrente,
    required this.chao,
    required this.agua,
  });

  /// 4 cores do céu, de cima para baixo.
  final List<Color> ceu;

  /// Nuvem: brilho, corpo, sombra.
  final List<Color> nuvem;

  /// Morro: corpo e borda de cima.
  final List<Color> morroFundo;
  final List<Color> morroFrente;

  /// Campo: duas cores misturadas.
  final List<Color> chao;

  /// Mar: corpo, reflexo.
  final List<Color> agua;
}


_Paleta _paleta(EstadoCeu e, bool noite, bool crepusculo) {
  final cinza = e == EstadoCeu.nublado || e == EstadoCeu.chuva || e == EstadoCeu.trovoada;
  final List<Color> nuvem = switch ((e, noite, crepusculo)) {
    (EstadoCeu.trovoada, _, _) => const [Color(0xFF5A6170), Color(0xFF454B57), Color(0xFF32373F)],
    (EstadoCeu.chuva, true, _) => const [Color(0xFF4A5366), Color(0xFF39414F), Color(0xFF2A303B)],
    (EstadoCeu.chuva, false, _) => const [Color(0xFF8A95A3), Color(0xFF6E7987), Color(0xFF525C69)],
    (_, true, _) => const [Color(0xFF5A6684), Color(0xFF424D69), Color(0xFF2E374D)],
    (EstadoCeu.nublado, false, _) => const [Color(0xFFE9EDF1), Color(0xFFC9D0D8), Color(0xFF9AA5B2)],
    (_, false, true) => const [Color(0xFFFFE2C2), Color(0xFFF0B49A), Color(0xFFB27786)],
    _ => const [Color(0xFFFFFFFF), Color(0xFFE6EDF6), Color(0xFFB5C4D8)],
  };
  if (noite) {
    return _Paleta(
      ceu: switch (e) {
        EstadoCeu.limpo => const [Color(0xFF060B20), Color(0xFF0D1A40), Color(0xFF182C5E), Color(0xFF27427C)],
        EstadoCeu.parcial => const [Color(0xFF0A122C), Color(0xFF142147), Color(0xFF21345D), Color(0xFF324772)],
        EstadoCeu.nublado => const [Color(0xFF151A25), Color(0xFF202836), Color(0xFF2C3545), Color(0xFF3A4455)],
        EstadoCeu.chuva => const [Color(0xFF0F131B), Color(0xFF181E29), Color(0xFF232B37), Color(0xFF303946)],
        EstadoCeu.trovoada => const [Color(0xFF0A0C11), Color(0xFF13161E), Color(0xFF1C202A), Color(0xFF282D38)],
      },
      nuvem: nuvem,
      morroFundo: const [Color(0xFF1A2836), Color(0xFF243545)],
      morroFrente: const [Color(0xFF111C26), Color(0xFF1A2A36)],
      chao: const [Color(0xFF0F1F17), Color(0xFF15291E)],
      agua: const [Color(0xFF0C1828), Color(0xFF3A5478)],
    );
  }
  if (crepusculo && !cinza) {
    return _Paleta(
      ceu: const [Color(0xFF2B3D78), Color(0xFF6D5A9C), Color(0xFFD9775E), Color(0xFFF5C27A)],
      nuvem: nuvem,
      morroFundo: const [Color(0xFF6A4D6C), Color(0xFF84617F)],
      morroFrente: const [Color(0xFF46334E), Color(0xFF5C4462)],
      chao: const [Color(0xFF3B4A3A), Color(0xFF465640)],
      agua: const [Color(0xFF5A4778), Color(0xFFF2B27C)],
    );
  }
  if (cinza) {
    return _Paleta(
      ceu: switch (e) {
        EstadoCeu.nublado => const [Color(0xFF6B7A8C), Color(0xFF8390A1), Color(0xFFA0ABB8), Color(0xFFC0C8D1)],
        EstadoCeu.chuva => const [Color(0xFF444E5C), Color(0xFF586373), Color(0xFF6D7989), Color(0xFF86919F)],
        _ => const [Color(0xFF242932), Color(0xFF323844), Color(0xFF434A57), Color(0xFF575F6C)],
      },
      nuvem: nuvem,
      morroFundo: const [Color(0xFF5B7566), Color(0xFF6C8676)],
      morroFrente: const [Color(0xFF46604F), Color(0xFF587260)],
      chao: const [Color(0xFF4C6B45), Color(0xFF587A4F)],
      agua: const [Color(0xFF4B5E6D), Color(0xFF8FA2B2)],
    );
  }
  return _Paleta(
    ceu: e == EstadoCeu.limpo
        ? const [Color(0xFF2A6BD0), Color(0xFF4A8FE4), Color(0xFF86BFF1), Color(0xFFC8E6F8)]
        : const [Color(0xFF3874C7), Color(0xFF5996DE), Color(0xFF91C4EC), Color(0xFFCEE5F3)],
    nuvem: nuvem,
    morroFundo: const [Color(0xFF5E9C78), Color(0xFF79B48D)],
    morroFrente: const [Color(0xFF3C7D4E), Color(0xFF52975F)],
    chao: const [Color(0xFF4C9A3A), Color(0xFF5DAD45)],
    agua: const [Color(0xFF2D6CB0), Color(0xFFB8DDF7)],
  );
}

typedef _Px = void Function(int x, int y, Color c, [int largura, int altura]);

/// Matriz de Bayer 4×4, para o degradê com pontilhado dos jogos de 16 bits.
const _bayer = [
  [0, 8, 2, 10],
  [12, 4, 14, 6],
  [3, 11, 1, 9],
  [15, 7, 13, 5],
];

/// Número pseudoaleatório fixo para a posição [i] (sempre o mesmo desenho).
double _sorteio(int i, int semente) {
  var x = (i * 374761393 + semente * 668265263) & 0x7fffffff;
  x = ((x ^ (x >> 13)) * 1274126177) & 0x7fffffff;
  return (x & 0xffff) / 0xffff;
}

/// Céu em pixel art: cada "pixel" do desenho vale [tamanhoPixel] pontos da tela.
/// Desenho próprio do app, feito por código (sem imagens de terceiros).
class PintorCeuPixel extends CustomPainter {
  PintorCeuPixel({
    required this.estado,
    required this.noite,
    required this.alturaSol,
    required this.litoral,
    required this.idadeLua,
    required this.quadro,
    this.paisagem = Paisagem.morros,
    this.natal = false,
  }) : super(repaint: quadro);

  /// Mostra o trenó com renas atravessando o céu.
  final bool natal;

  static const tamanhoPixel = 3.0;

  final EstadoCeu estado;
  final bool noite;
  final double? alturaSol;
  final bool litoral;
  final double? idadeLua;
  final ValueListenable<int> quadro;
  final Paisagem paisagem;

  bool get _crepusculo =>
      alturaSol != null && alturaSol! > -5 && alturaSol! < 7;

  static final Map<String, ui.Picture> _cacheFixo = {};

  @override
  void paint(Canvas canvas, Size size) {
    final s = tamanhoPixel;
    final cols = (size.width / s).ceil();
    final linhas = (size.height / s).ceil();
    final pal = _paleta(estado, noite, _crepusculo);
    final ceuCores = switch (paisagem) {
      Paisagem.vulcao => noite
          ? const [Color(0xFF1A0A0A), Color(0xFF3A1414), Color(0xFF5E2318), Color(0xFF8A3A1E)]
          : const [Color(0xFF8C5A3C), Color(0xFFC07A4A), Color(0xFFE6A060), Color(0xFFF5C98A)],
      Paisagem.deserto => noite
          ? const [Color(0xFF0E1630), Color(0xFF1A2444), Color(0xFF2C3254), Color(0xFF4A3F58)]
          : const [Color(0xFF4F8FCF), Color(0xFF7FB0DA), Color(0xFFB9CFD6), Color(0xFFEBD9AE)],
      Paisagem.neve => noite
          ? const [Color(0xFF141C2E), Color(0xFF22304A), Color(0xFF34455F), Color(0xFF4A5C78)]
          : const [Color(0xFF8FA8C4), Color(0xFFAFC2D6), Color(0xFFCAD7E4), Color(0xFFE3EAF1)],
      _ => pal.ceu,
    };
    final q = quadro.value;
    // Onde termina o céu e começam os morros e o chão.
    final linhaChao = (linhas * 0.80).round();

    final p = Paint()..isAntiAlias = false;
    void px(int x, int y, Color c, [int largura = 1, int altura = 1]) {
      p.color = c;
      canvas.drawRect(Rect.fromLTWH(x * s, y * s, largura * s, altura * s), p);
    }

    // 1) Céu com degradê pontilhado (fixo, guardado em cache).
    final chave = '${estado.name}|${paisagem.name}|$noite|$_crepusculo|$cols|$linhas';
    var fixo = _cacheFixo[chave];
    if (fixo == null) {
      if (_cacheFixo.length > 8) _cacheFixo.clear();
      final gravador = ui.PictureRecorder();
      final c2 = Canvas(gravador);
      final p2 = Paint()..isAntiAlias = false;
      for (var y = 0; y < linhaChao; y++) {
        final t = y / (linhaChao - 1) * 3;
        final i = t.floor().clamp(0, 2);
        final f = t - i;
        // Linha inteira de uma cor só quando não há pontilhado.
        final limiar = (f * 16).floor();
        for (var x = 0; x < cols; x++) {
          final usaProxima = _bayer[y % 4][x % 4] < limiar;
          p2.color = ceuCores[usaProxima ? i + 1 : i];
          c2.drawRect(Rect.fromLTWH(x * s, y * s, s, s), p2);
        }
      }
      fixo = gravador.endRecording();
      _cacheFixo[chave] = fixo;
    }
    canvas.drawPicture(fixo);

    // 2) Estrelas piscando.
    if (noite && estado != EstadoCeu.chuva && estado != EstadoCeu.trovoada &&
        paisagem != Paisagem.neve) {
      final n = (cols * (estado == EstadoCeu.nublado ? 0.08 : 0.35)).round();
      for (var i = 0; i < n; i++) {
        final x = (_sorteio(i, 1) * cols).floor();
        final y = (_sorteio(i, 2) * linhaChao * 0.7).floor();
        final fase = (q + i * 7) % 48;
        if (fase < 2) continue; // apagada por um instante
        final forte = fase > 44 && i % 3 == 0;
        px(x, y, forte ? const Color(0xFFFFFFFF) : const Color(0xFFBFD0FF));
        if (forte) {
          const brilho = Color(0x99FFFFFF);
          px(x - 1, y, brilho);
          px(x + 1, y, brilho);
          px(x, y - 1, brilho);
          px(x, y + 1, brilho);
        }
      }
    }

    // 3) Sol (altura no céu conforme a hora) ou lua (com a fase do dia).
    final mostraAstro = estado == EstadoCeu.limpo || estado == EstadoCeu.parcial;
    final ax = cols - 16;
    if (mostraAstro && !noite) {
      final alt = (alturaSol ?? 45).clamp(0.0, 50.0);
      final ay = (linhaChao - 8 - (linhaChao - 20) * (alt / 50)).round();
      const raio = 6;
      final brilhoRaio = (q ~/ 6).isEven;
      final corRaio = _crepusculo ? const Color(0xFFFFB46B) : const Color(0xFFFFF1A8);
      // Raios: oito direções, comprimento alternando.
      final comp = brilhoRaio ? 3 : 2;
      for (var k = 1; k <= comp; k++) {
        final d = raio + 1 + k;
        px(ax + d, ay, corRaio);
        px(ax - d, ay, corRaio);
        px(ax, ay + d, corRaio);
        px(ax, ay - d, corRaio);
        final dd = ((raio + k) * 0.75).round();
        px(ax + dd, ay + dd, corRaio);
        px(ax - dd, ay + dd, corRaio);
        px(ax + dd, ay - dd, corRaio);
        px(ax - dd, ay - dd, corRaio);
      }
      for (var y = -raio; y <= raio; y++) {
        for (var x = -raio; x <= raio; x++) {
          final r2 = x * x + y * y;
          if (r2 > raio * raio + 2) continue;
          final cor = _crepusculo
              ? (r2 > (raio - 2) * (raio - 2) ? const Color(0xFFF28A3C) : const Color(0xFFFFC266))
              : (r2 > (raio - 2) * (raio - 2)
                  ? const Color(0xFFFFC93C)
                  : (x < 0 && y < 0 ? const Color(0xFFFFF7C2) : const Color(0xFFFFE066)));
          px(ax + x, ay + y, cor);
        }
      }
    } else if (mostraAstro && noite && idadeLua != null) {
      const ay = 14;
      const raio = 6;
      final k = math.cos(2 * math.pi * idadeLua!);
      final crescente = idadeLua! < 0.5;
      for (var y = -raio; y <= raio; y++) {
        for (var x = -raio; x <= raio; x++) {
          if (x * x + y * y > raio * raio + 2) continue;
          final ny = y / (raio + 0.5);
          final meia = math.sqrt(math.max(0, 1 - ny * ny));
          // Hemisfério sul: crescente iluminada à esquerda.
          final nx = -(x + 0.5) / (raio + 0.5);
          final xt = meia * k;
          final iluminado = crescente ? nx > xt : nx < -xt;
          final cor = iluminado
              ? ((x + y) < -3 ? const Color(0xFFFFF6D0) : const Color(0xFFF2DE8A))
              : const Color(0xFF2E3A58);
          px(ax + x, ay + y, cor);
        }
      }
    }

    // 4) Nuvens andando devagar para a direita.
    final nuvens = paisagem == Paisagem.vulcao ? 0 : switch (estado) {
      EstadoCeu.limpo => 0,
      EstadoCeu.parcial => 3,
      EstadoCeu.nublado => 6,
      EstadoCeu.chuva || EstadoCeu.trovoada => 7,
    };
    final pesada = estado == EstadoCeu.chuva || estado == EstadoCeu.trovoada;
    final corNuvem = paisagem == Paisagem.neve && !noite
        ? const [Color(0xFFFFFFFF), Color(0xFFE8EEF4), Color(0xFFC2CEDA)]
        : pal.nuvem;
    for (var i = 0; i < nuvens; i++) {
      final larg = 14 + (_sorteio(i, 5) * (pesada ? 18 : 12)).floor();
      final alto = (larg * 0.42).round();
      final y0 = pesada
          ? (_sorteio(i, 6) * linhaChao * 0.30).floor() - 2
          : 6 + (_sorteio(i, 6) * linhaChao * 0.45).floor();
      // Velocidade: 1 pixel a cada 8 a 20 quadros.
      final passo = 8 + (_sorteio(i, 7) * 12).floor();
      final percurso = cols + larg * 2;
      final x0 = ((_sorteio(i, 8) * percurso).floor() + q ~/ passo) % percurso - larg;
      _nuvem(px, x0, y0, larg, alto, corNuvem);
    }

    // 4b) Natal: trenó com renas atravessando o céu, pequeno, no alto.
    if (natal) {
      const largura = 23;
      final passo = 2; // 1 pixel a cada 2 quadros (~6 pixels por segundo)
      final percurso = cols + largura + 160; // pausa entre uma passagem e outra
      final x = (q ~/ passo) % percurso - largura;
      if (x < cols) _treno(px, x, 1, q);
    }

    // 5) Paisagem: morros com mar ou campo, ou um cenário do tipo de dia.
    switch (paisagem) {
      case Paisagem.morros:
        _morros(px, cols, linhas, linhaChao, q, pal);
      case Paisagem.campo:
        _campo(px, cols, linhas, linhaChao, q, pal);
      case Paisagem.deserto:
        _deserto(px, cols, linhas, linhaChao, q);
      case Paisagem.vulcao:
        _vulcao(px, cols, linhas, linhaChao, q);
      case Paisagem.farol:
        _farol(px, cols, linhas, linhaChao, q);
      case Paisagem.cidade:
        _cidade(px, cols, linhas, linhaChao, q);
      case Paisagem.neve:
        _neve(px, cols, linhas, linhaChao, q);
    }

    // 7) Chuva caindo na diagonal (no frio, a neve já cai no lugar dela).
    if (pesada && paisagem != Paisagem.neve) {
      final gota = noite ? const Color(0xAA8EA3C4) : const Color(0xBBD5E6F7);
      final n = (cols * 0.7).round();
      for (var i = 0; i < n; i++) {
        final vel = 3 + (i % 3);
        final y = ((_sorteio(i, 14) * linhas).floor() + q * vel) % (linhas + 4) - 4;
        final x = ((_sorteio(i, 15) * cols).floor() - (q * vel) ~/ 3) % cols;
        px(x, y, gota);
        px(x, y + 1, gota);
        px(x - 1, y + 2, gota);
      }
    }

    // 8) Relâmpago de vez em quando.
    if (estado == EstadoCeu.trovoada) {
      final ciclo = q % 70;
      if (ciclo == 0 || ciclo == 1 || ciclo == 4) {
        canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0x40FFFFFF));
        final bx = (cols * 0.6).round() + (q ~/ 70 % 3) * 7;
        const raio = Color(0xFFFFF0A0);
        var x = bx;
        for (var y = 8; y < linhaChao - 10; y++) {
          px(x, y, raio);
          if (y % 4 == 0) x += (y ~/ 4).isEven ? -2 : 1;
          px(x + 1, y, raio);
        }
      }
    }

    // 9) Sombra atrás do texto (canto de cima à esquerda), em pixels com pontilhado.
    // (O degradê radial do Flutter deixava uma linha fina visível em alguns celulares.)
    final chaveSombra = 'sombra|$cols|$linhas';
    var sombra = _cacheFixo[chaveSombra];
    if (sombra == null) {
      final gravador = ui.PictureRecorder();
      final c2 = Canvas(gravador);
      final p2 = Paint()..isAntiAlias = false;
      final raio = linhas * 1.35;
      for (var y = 0; y < linhas; y++) {
        for (var x = 0; x < cols; x++) {
          final d = math.sqrt(x * x + y * y) / raio;
          if (d >= 1) continue;
          // Intensidade de 0 a 0,65, em 12 degraus, com pontilhado entre degraus.
          final v = math.pow(1 - d, 1.6) * 12;
          final degrau = v.floor() + (_bayer[y % 4][x % 4] < ((v - v.floor()) * 16) ? 1 : 0);
          if (degrau <= 0) continue;
          p2.color = Color.fromARGB((degrau / 12 * 166).round(), 0, 0, 0);
          c2.drawRect(Rect.fromLTWH(x * s, y * s, s, s), p2);
        }
      }
      sombra = gravador.endRecording();
      _cacheFixo[chaveSombra] = sombra;
    }
    canvas.drawPicture(sombra);
  }

  // ---------- Paisagens ----------

  /// Padrão: morros com árvores e, na frente, mar (litoral) ou campo.
  void _morros(_Px px, int cols, int linhas, int linhaChao, int q, _Paleta pal) {
    for (var x = 0; x < cols; x++) {
      final hf = (linhaChao - 16 + 5 * math.sin(x * 0.045 + 1.3) + 3 * math.sin(x * 0.13 + 0.4))
          .round();
      px(x, hf, pal.morroFundo[1]);
      px(x, hf + 1, pal.morroFundo[0], 1, linhaChao - hf);
      final hn = (linhaChao - 7 + 3 * math.sin(x * 0.07 + 4.1) + 2 * math.sin(x * 0.19 + 2.2))
          .round();
      px(x, hn, pal.morroFrente[1]);
      px(x, hn + 1, pal.morroFrente[0], 1, linhaChao - hn + 1);
    }
    final arvores = (cols / 9).floor();
    for (var i = 0; i < arvores; i++) {
      final x = (i * 9 + _sorteio(i, 9) * 6).floor();
      final base = (linhaChao - 7 + 3 * math.sin(x * 0.07 + 4.1) + 2 * math.sin(x * 0.19 + 2.2))
          .round();
      _arvore(px, x, base, 3 + (_sorteio(i, 10) * 3).floor(), pal.morroFrente);
    }
    final altoChao = linhas - linhaChao;
    if (litoral) {
      px(0, linhaChao, pal.agua[0], cols, altoChao);
      final n = (cols * altoChao / 40).round();
      for (var i = 0; i < n; i++) {
        final y = linhaChao + 1 + (_sorteio(i, 11) * (altoChao - 1)).floor();
        final larg = 2 + (_sorteio(i, 12) * 4).floor();
        final x = ((_sorteio(i, 13) * cols).floor() + q ~/ (10 + i % 7)) % (cols + 8) - 4;
        if ((q + i * 5) % 36 < 4) continue;
        px(x, y, pal.agua[1].withValues(alpha: 0.55), larg);
      }
      px(0, linhaChao, pal.agua[1].withValues(alpha: 0.35), cols);
    } else {
      _chaoPontilhado(px, cols, linhaChao, linhas, pal.chao);
    }
  }

  void _chaoPontilhado(_Px px, int cols, int de, int ate, List<Color> cores) {
    for (var y = de; y < ate; y++) {
      for (var x = 0; x < cols; x++) {
        px(x, y, cores[_bayer[y % 4][x % 4] < 6 ? 0 : 1]);
      }
    }
  }

  void _arvore(_Px px, int x, int base, int alto, List<Color> morro) {
    final copa = Color.lerp(morro[1], const Color(0xFF000000), 0.22)!;
    final clara = Color.lerp(morro[1], const Color(0xFFFFFFFF), 0.12)!;
    final escura = Color.lerp(morro[0], const Color(0xFF000000), 0.35)!;
    px(x, base - 1, escura);
    for (var y = 0; y < alto; y++) {
      final meia = y == 0 || y == alto - 1 ? 0 : 1;
      px(x - meia, base - 2 - y, copa, meia * 2 + 1);
    }
    px(x - (alto > 2 ? 1 : 0), base - 1 - alto, clara);
    px(x + 1, base - 2, escura);
  }

  /// Dia bom: campo aberto, caminho de terra, flores e uma torre de pedra ao longe.
  void _campo(_Px px, int cols, int linhas, int linhaChao, int q, _Paleta pal) {
    int fundo(int x) =>
        (linhaChao - 14 + 4 * math.sin(x * 0.05 + 0.7) + 2 * math.sin(x * 0.15 + 1.9)).round();
    for (var x = 0; x < cols; x++) {
      final hf = fundo(x);
      px(x, hf, pal.morroFundo[1]);
      px(x, hf + 1, pal.morroFundo[0], 1, linhaChao - hf);
    }
    // Torre de pedra com bandeira.
    final tx = (cols * 0.70).round();
    final base = fundo(tx) + 1;
    const alta = 15;
    final pedra = noite ? const Color(0xFF3B4150) : const Color(0xFF9A958A);
    final sombra = noite ? const Color(0xFF2B303C) : const Color(0xFF77736A);
    px(tx - 2, base - alta, pedra, 5, alta);
    px(tx + 2, base - alta, sombra, 1, alta);
    px(tx - 3, base - alta - 1, pedra, 7, 1);
    for (final d in [-3, 0, 3]) {
      px(tx + d, base - alta - 3, pedra, 1, 2);
    }
    final luz = noite
        ? ((q ~/ 30) % 5 == 0 ? const Color(0xFFFFB84D) : const Color(0xFFFFD27A))
        : const Color(0xFF2A2620);
    px(tx, base - alta + 4, luz, 1, 2);
    px(tx, base - alta - 8, sombra, 1, 5);
    const bandeira = Color(0xFFD9483B);
    final onda = (q ~/ 4).isEven;
    px(tx + 1, base - alta - 8, bandeira, 3, 1);
    px(tx + 1, base - alta - 7, bandeira, onda ? 2 : 3, 1);

    // Planície até embaixo.
    for (var x = 0; x < cols; x++) {
      final hn = (linhaChao - 5 + 2 * math.sin(x * 0.06 + 3.0)).round();
      px(x, hn, Color.lerp(pal.chao[1], const Color(0xFFFFFFFF), 0.12)!);
      for (var y = hn + 1; y < linhas; y++) {
        px(x, y, pal.chao[_bayer[y % 4][x % 4] < 6 ? 0 : 1]);
      }
    }
    // Caminho de terra que se alarga até a frente.
    final terra = noite ? const Color(0xFF4D4235) : const Color(0xFFC9A66B);
    final terraEsc = noite ? const Color(0xFF3A3128) : const Color(0xFFA8864E);
    final inicio = linhaChao - 4;
    for (var y = inicio; y < linhas; y++) {
      final d = y - inicio;
      final cx = cols * 0.42 + 4 * math.sin(d * 0.22);
      final meia = 0.6 + d * 0.38;
      final x0 = (cx - meia).round();
      final x1 = (cx + meia).round();
      px(x0, y, terraEsc);
      if (x1 - x0 > 1) px(x0 + 1, y, terra, x1 - x0 - 1);
      px(x1, y, terraEsc);
    }
    // Flores.
    const coresFlor = [Color(0xFFFFE066), Color(0xFFFFFFFF), Color(0xFFE85A5A), Color(0xFFB98CFF)];
    final nFlores = (cols * 0.3).round();
    for (var i = 0; i < nFlores; i++) {
      final x = (_sorteio(i, 31) * cols).floor();
      final y = linhaChao - 2 + (_sorteio(i, 32) * (linhas - linhaChao + 1)).floor();
      if ((x - cols * 0.42).abs() < 3 + (y - inicio) * 0.4) continue;
      final cor = coresFlor[i % coresFlor.length];
      px(x, y, noite ? cor.withValues(alpha: 0.35) : cor);
    }
    // Árvores grandes no campo.
    for (final f in [0.10, 0.80, 0.93]) {
      final x = (cols * f).round();
      final b = (linhaChao - 5 + 2 * math.sin(x * 0.06 + 3.0)).round();
      _arvore(px, x, b, 6, pal.morroFrente);
      _arvore(px, x + 1, b, 5, pal.morroFrente);
    }
    // Vaga-lumes à noite.
    if (noite) {
      for (var i = 0; i < 10; i++) {
        if ((q + i * 9) % 30 > 14) continue;
        final x = ((_sorteio(i, 33) * cols) + math.sin((q + i * 7) * 0.1) * 3).round();
        final y = linhaChao - 6 + (_sorteio(i, 34) * 10).floor();
        px(x, y, const Color(0xFFD8FF7A));
      }
    }
  }

  /// Calor forte: vulcão com lava, fumaça, chão de pedra rachado e brasas subindo.
  void _vulcao(_Px px, int cols, int linhas, int linhaChao, int q) {
    final rocha = noite ? const Color(0xFF241A18) : const Color(0xFF4A3832);
    final rochaClara = noite ? const Color(0xFF34261F) : const Color(0xFF6A5045);
    final rochaEsc = noite ? const Color(0xFF150F0E) : const Color(0xFF32261F);
    const lava = Color(0xFFFF6A1A);
    const lavaClara = Color(0xFFFFC34A);
    final cx = (cols * 0.62).round();
    final pico = linhaChao - 36;
    const cratera = 4;
    for (var x = 0; x < cols; x++) {
      final dist = (x - cx).abs();
      final topo = dist <= cratera
          ? pico + 1
          : pico + ((dist - cratera) * 0.85).round() + (_sorteio(x, 21) * 2).floor();
      if (topo >= linhaChao) continue;
      px(x, topo, x < cx ? rochaClara : rocha);
      px(x, topo + 1, x < cx ? rocha : rochaEsc, 1, linhaChao - topo);
    }
    // Rios de lava descendo.
    for (final r in [-1, 1]) {
      for (var y = pico + 1; y < linhaChao; y++) {
        final x = cx + r * (2 + ((y - pico) * 0.55).round() + (math.sin(y * 0.6) * 1.2).round());
        px(x, y, (y - q) % 6 == 0 ? lavaClara : lava);
      }
    }
    // Cratera pulsando.
    final pulso = (q ~/ 5) % 3;
    px(cx - cratera + 1, pico, pulso == 0 ? lavaClara : lava, cratera * 2 - 1);
    px(cx - cratera + 2, pico - 1, const Color(0x88FF8A3A), cratera * 2 - 3);
    // Fumaça subindo.
    for (var i = 0; i < 7; i++) {
      final idade = (q ~/ 2 + i * 9) % 60;
      final y = pico - 2 - idade ~/ 2;
      final x = cx + (math.sin((idade + i * 13) * 0.15) * 3).round() + idade ~/ 10;
      final r = 1 + idade ~/ 15;
      final alfa = (170 - idade * 2).clamp(30, 170);
      final cor = noite
          ? Color.fromARGB(alfa, 60, 52, 50)
          : Color.fromARGB(alfa, 110, 100, 96);
      for (var dy = -r; dy <= r; dy++) {
        for (var dx = -r; dx <= r; dx++) {
          if (dx * dx + dy * dy <= r * r + 1) px(x + dx, y + dy, cor);
        }
      }
    }
    // Pedras recortadas na frente.
    for (var x = 0; x < cols; x++) {
      final h = linhaChao - 8 + (3 * math.sin(x * 0.09 + 0.5)).round() -
          (_sorteio(x ~/ 2, 23) * 3).floor();
      px(x, h, rochaClara);
      px(x, h + 1, rocha, 1, linhas - h);
    }
    // Rachaduras com lava pulsando.
    final nRachas = cols ~/ 8;
    for (var i = 0; i < nRachas; i++) {
      var x = (_sorteio(i, 24) * cols).floor();
      var y = linhaChao + 1 + (_sorteio(i, 25) * (linhas - linhaChao - 2)).floor();
      final cor = math.sin((q + i * 7) * 0.25) > 0 ? lavaClara : lava;
      final comp = 3 + (_sorteio(i, 26) * 4).floor();
      for (var k = 0; k < comp; k++) {
        px(x, y, cor);
        x += 1;
        if (k.isOdd) y += (_sorteio(i + k, 27) > 0.5) ? 1 : -1;
      }
    }
    // Brasas subindo.
    final nBrasas = (cols * 0.25).round();
    for (var i = 0; i < nBrasas; i++) {
      final vida = (q + i * 11) % 50;
      final x = (_sorteio(i, 28) * cols + math.sin((vida + i) * 0.3) * 2).round();
      final y = linhas - 2 - vida;
      px(x, y, vida < 25 ? lavaClara : lava.withValues(alpha: 0.6));
    }
  }

  /// Calor forte (35 a 39 °C): cidade de barro com cúpulas no deserto, muralha, oásis com
  /// palmeiras, dunas, ar tremendo de calor e um camelo passando. Desenho próprio do app.
  void _deserto(_Px px, int cols, int linhas, int linhaChao, int q) {
    final duna = noite ? const Color(0xFF4A3A30) : const Color(0xFFD8A862);
    final dunaClara = noite ? const Color(0xFF5E4A3C) : const Color(0xFFEABF7C);
    final areia = noite ? const Color(0xFF5A4636) : const Color(0xFFE2B66E);
    final areiaClara = noite ? const Color(0xFF6E5642) : const Color(0xFFF0CD8C);
    final areiaEsc = noite ? const Color(0xFF45352A) : const Color(0xFFC9964F);
    final parede = noite ? const Color(0xFF6A4E3E) : const Color(0xFFE0A878);
    final paredeSombra = noite ? const Color(0xFF4E3A2E) : const Color(0xFFB98058);
    final paredeClara = noite ? const Color(0xFF7C5C48) : const Color(0xFFF4CDA2);
    final cupula = noite ? const Color(0xFF34505E) : const Color(0xFF3A8CA6);
    final cupulaClara = noite ? const Color(0xFF4C6E7E) : const Color(0xFF79C2D4);
    final janela = noite ? const Color(0xFFFFC866) : const Color(0xFF5A3826);

    // Dunas ao fundo.
    int fundo(int x) =>
        (linhaChao - 12 + 4 * math.sin(x * 0.04 + 2.1) + 2 * math.sin(x * 0.11 + 0.3)).round();
    for (var x = 0; x < cols; x++) {
      final hf = fundo(x);
      px(x, hf, dunaClara);
      px(x, hf + 1, duna, 1, linhaChao - hf + 2);
    }

    // Cidade: (deslocamento, largura, altura, telhado: 0 plano, 1 cúpula, 2 torre com cúpula).
    const predios = [
      (0, 10, 10, 0), (8, 7, 17, 0), (14, 15, 12, 1), (28, 7, 22, 2),
      (34, 12, 9, 0), (44, 9, 13, 1), (52, 11, 8, 0),
    ];
    final x0 = (cols * 0.62).round() - 31;
    final base = linhaChao - 1;
    for (final (dx, w, h, telhado) in predios) {
      final bx = x0 + dx;
      final topo = base - h;
      px(bx, topo, paredeClara, w, 1);
      px(bx, topo + 1, parede, w - 1, h);
      px(bx + w - 1, topo + 1, paredeSombra, 1, h);
      if (telhado == 0) {
        // Mureta com ameias.
        for (var k = 0; k < w; k += 2) {
          px(bx + k, topo - 1, paredeClara);
        }
      } else {
        final r = telhado == 1 ? (w - 3) ~/ 2 : (w - 1) ~/ 2;
        final cx = bx + w ~/ 2;
        for (var dy = 0; dy <= r; dy++) {
          final meia = math.sqrt(r * r - dy * dy).round();
          px(cx - meia, topo - dy, cupula, meia * 2 + 1);
          if (meia > 1) px(cx - meia + 1, topo - dy, cupulaClara, 1 + meia ~/ 2);
        }
        px(cx, topo - r - 2, paredeClara, 1, 2);
      }
      // Janelas em arco, em fileiras.
      for (var y = topo + 3; y < base - 3; y += 5) {
        for (var k = 2; k < w - 2; k += 4) {
          px(bx + k, y, janela, 1, 2);
        }
      }
    }
    // Muralha na frente, com ameias e portão em arco.
    final muroTopo = base - 4;
    px(x0 - 4, muroTopo, paredeClara, 71, 1);
    px(x0 - 4, muroTopo + 1, parede, 71, base - muroTopo + 1);
    for (var k = 0; k < 71; k += 3) {
      px(x0 - 4 + k, muroTopo - 1, paredeClara);
    }
    final portao = x0 + 29;
    px(portao, muroTopo + 2, noite ? const Color(0xFF2A1E18) : const Color(0xFF6E4630), 5, 4);
    px(portao + 1, muroTopo + 1, noite ? const Color(0xFF2A1E18) : const Color(0xFF6E4630), 3, 1);
    if (noite) {
      // Lanternas acesas dos lados do portão.
      final acesa = (q ~/ 8) % 5 == 0 ? const Color(0xFFFFE6A0) : const Color(0xFFFFB84D);
      px(portao - 2, muroTopo + 1, acesa);
      px(portao + 6, muroTopo + 1, acesa);
    }

    // Areia na frente, com ondulações do vento.
    int frente(int x) => (linhaChao - 2 + 1.5 * math.sin(x * 0.05 + 1.0)).round();
    for (var x = 0; x < cols; x++) {
      final hn = frente(x);
      px(x, hn, areiaClara);
      for (var y = hn + 1; y < linhas; y++) {
        px(x, y, _bayer[y % 4][x % 4] < 5 ? areiaClara : areia);
      }
    }
    final nOndas = (cols * (linhas - linhaChao) / 70).round();
    for (var i = 0; i < nOndas; i++) {
      final x = (_sorteio(i, 41) * cols).floor();
      final y = linhaChao + 2 + (_sorteio(i, 42) * (linhas - linhaChao - 3)).floor();
      px(x, y, areiaEsc, 3);
      px(x + 3, y - 1, areiaEsc, 2);
    }

    // Oásis com palmeiras à direita e palmeiras perto da muralha.
    final ox = (cols * 0.88).round();
    final agua = noite ? const Color(0xFF2E4E6E) : const Color(0xFF4FA6C8);
    final aguaClara = noite ? const Color(0xFF4A6E92) : const Color(0xFFA6DCEC);
    for (var dy = 0; dy < 3; dy++) {
      final meia = dy == 1 ? 9 : 7;
      px(ox - meia, linhaChao + 2 + dy, agua, meia * 2 + 1);
    }
    px(ox - 5 + (q ~/ 10) % 6, linhaChao + 3, aguaClara, 3);
    _palmeira(px, ox - 8, linhaChao + 2, 11, q);
    _palmeira(px, ox + 7, linhaChao + 2, 8, q + 6);
    _palmeira(px, x0 - 7, frente(x0 - 7) + 1, 10, q + 3);

    // Ar tremendo de calor (só de dia).
    if (!noite) {
      for (var i = 0; i < 6; i++) {
        final y = linhaChao - 14 + (_sorteio(i, 43) * 12).floor();
        final x = (_sorteio(i, 44) * cols).floor() + (math.sin((q + i * 9) * 0.2) * 2).round();
        if ((q + i * 13) % 40 < 10) continue;
        px(x, y, const Color(0x30FFFFFF), 8 + i % 3 * 3);
      }
    }

    // Camelo atravessando devagar, de frente para a direita.
    const camelo = [
      '.......XX.',
      '..XX...XXX',
      '.XXXX..X..',
      'XXXXXXXX..',
      '.XXXXXX...',
    ];
    final pernas = (q ~/ 8).isEven ? '.X..X.X...' : '..X.X..X..';
    final corCamelo = noite ? const Color(0xFF3A2C22) : const Color(0xFFA0703E);
    final percurso = cols + 60;
    final cxCam = (q ~/ 6) % percurso - 12;
    final cyCam = linhas - 9;
    for (var r = 0; r < camelo.length + 2; r++) {
      final linha = r < camelo.length ? camelo[r] : pernas;
      for (var k = 0; k < linha.length; k++) {
        if (linha[k] == 'X') px(cxCam + k, cyCam + r, corCamelo);
      }
    }
  }

  void _palmeira(_Px px, int x, int base, int alto, int q) {
    final tronco = noite ? const Color(0xFF3A2C22) : const Color(0xFF8A6440);
    final folha = noite ? const Color(0xFF24402A) : const Color(0xFF4E8F3A);
    final folhaEsc = noite ? const Color(0xFF1A3020) : const Color(0xFF33692A);
    var tx = x;
    for (var k = 0; k < alto; k++) {
      if (k == alto ~/ 2) tx += 1;
      px(tx, base - 1 - k, tronco);
    }
    final topo = base - alto;
    final balanco = (q ~/ 12) % 2;
    for (final d in [-1, 1]) {
      for (var k = 1; k <= 5; k++) {
        px(tx + d * k, topo - 1 + (k * k) ~/ 6 + (k > 3 ? balanco : 0), k < 3 ? folha : folhaEsc);
      }
      for (var k = 1; k <= 3; k++) {
        px(tx + d * k, topo - 2 + k ~/ 2, folha);
      }
    }
    px(tx, topo - 2, folha);
    px(tx - 1, topo - 1, folha, 3);
    px(tx, topo, noite ? const Color(0xFF2A1E14) : const Color(0xFF5A3A1E));
  }

  /// Chuva forte ou trovoada: mar agitado, costão de pedra à direita e um farol com a luz
  /// girando. Desenho próprio, feito por código.
  void _farol(_Px px, int cols, int linhas, int linhaChao, int q) {
    final horizonte = linhaChao - 8;
    final marFundo = noite ? const Color(0xFF12253A) : const Color(0xFF395B78);
    final marMeio = noite ? const Color(0xFF1C3754) : const Color(0xFF4B7494);
    final crista = noite ? const Color(0xFF6F8CA8) : const Color(0xFFB9D0E0);
    final espuma = noite ? const Color(0xFFB8CBDD) : const Color(0xFFF4F8FB);
    final pedra = noite ? const Color(0xFF282D36) : const Color(0xFF59606C);
    final pedraEsc = noite ? const Color(0xFF1A1E26) : const Color(0xFF3F4550);
    final pedraClara = noite ? const Color(0xFF3A414D) : const Color(0xFF7C8492);
    final branco = noite ? const Color(0xFFC4CAD3) : const Color(0xFFF2F2EE);
    final brancoSombra = noite ? const Color(0xFF878D98) : const Color(0xFFBFC2C2);
    final vermelho = noite ? const Color(0xFF8A2A2A) : const Color(0xFFC23B32);
    final vermelhoSombra = noite ? const Color(0xFF5A1A1A) : const Color(0xFF8A2822);
    final ferro = noite ? const Color(0xFF15181E) : const Color(0xFF2E323A);
    const luz = Color(0xFFFFE89A);
    final capim = noite ? const Color(0xFF1E2A22) : const Color(0xFF3E5A44);

    // Mar, com uma faixa pontilhada mais clara logo abaixo do horizonte.
    px(0, horizonte, marFundo, cols, linhas - horizonte);
    for (var y = horizonte; y < horizonte + 3; y++) {
      for (var x = 0; x < cols; x++) {
        if (_bayer[y % 4][x % 4] < 6 - (y - horizonte) * 2) px(x, y, marMeio);
      }
    }

    // Ondas: fileiras de cristas indo para a direita, maiores e mais rápidas perto da frente.
    var fila = 0;
    for (var y = horizonte + 3; y < linhas + 3; y += 2 + fila ~/ 2, fila++) {
      final t = ((y - horizonte) / (linhas - horizonte)).clamp(0.0, 1.0);
      final comprimento = (9 + t * 16).round();
      final alta = (1 + t * 3).round();
      final passo = (5 - t * 3).round().clamp(2, 5);
      final desloc = q ~/ passo + fila * 7;
      final corpo = (comprimento * 0.5).round();
      for (var x = 0; x < cols; x++) {
        final fase = (x - desloc) % comprimento;
        if (fase >= corpo) continue;
        final h = (alta * math.sin(math.pi * fase / corpo)).round();
        if (h <= 0) continue;
        px(x, y - h + 1, marMeio, 1, h);
        px(x, y - h, fase > corpo * 0.35 && fase < corpo * 0.75 && alta > 1 ? espuma : crista);
      }
    }

    // De dia: barco de pesca balançando no mar aberto. O farol só aparece à noite.
    if (!noite) {
      _barcoPesca(px, (cols * 0.62).round(), horizonte + ((linhas - horizonte) * 0.45).round(),
          q, marMeio, crista, espuma);
      return;
    }

    // Costão de pedra à direita, subindo do mar até um platô.
    final x0 = (cols * 0.70).round();
    final plato = horizonte - 3;
    int topo(int x) {
      final d = (x - x0) / (cols - x0);
      final subida = math.min(1.0, d * 2.0);
      return (linhas - (linhas - plato) * subida + 1.5 * math.sin(x * 0.9)).round();
    }
    for (var x = x0; x < cols; x++) {
      final tp = topo(x);
      if (tp >= linhas) continue;
      for (var y = tp; y < linhas; y++) {
        final b = _bayer[y % 4][x % 4];
        final borda = x < x0 + (linhas - y) * 0.42 + 2;
        px(x, y, borda ? pedraEsc : (b < 4 ? pedraEsc : pedra));
      }
      px(x, tp, pedraClara);
      // Tufos de capim escuro no alto do costão.
      if (tp <= plato + 1 && _sorteio(x, 53) < 0.5) px(x, tp - 1, capim);
    }

    // Espuma no pé do costão e o borrifo das ondas batendo nas pedras.
    final ey = horizonte + ((linhas - horizonte) * 0.55).round();
    for (var y = horizonte + 2; y < linhas; y++) {
      var ex = x0;
      while (ex < cols && topo(ex) > y) {
        ex++;
      }
      if ((y + q ~/ 3) % 3 != 0) px(ex - 1, y, espuma);
      if (y == ey) {
        final ciclo = q % 26;
        if (ciclo < 12) {
          final altura = ciclo < 6 ? ciclo * 2 : (12 - ciclo) * 2;
          for (var k = 0; k < 9; k++) {
            final dx = (_sorteio(k, 51) * 6).floor();
            final dy = (_sorteio(k, 52) * altura).round();
            px(ex - 1 - dx, y - dy, k.isEven ? espuma : crista);
          }
        }
      }
    }

    // Farol no platô: torre com faixas vermelhas e brancas, galeria, lanterna e teto.
    final fx = (cols * 0.84).round();
    final base = topo(fx) + 1;
    final alto = (plato - 7).clamp(7, 22);
    for (var i = 0; i < alto; i++) {
      final y = base - 1 - i;
      final meia = i < alto * 0.5 ? 2 : (i < alto * 0.85 ? 2 : 1);
      final faixa = (i ~/ 3).isEven;
      px(fx - meia, y, faixa ? vermelho : branco, meia * 2);
      px(fx + meia, y, faixa ? vermelhoSombra : brancoSombra);
    }
    final galeria = base - 1 - alto;
    px(fx - 2, galeria, ferro, 5);
    px(fx - 2, galeria - 1, ferro);
    px(fx + 2, galeria - 1, ferro);
    // A lanterna pisca forte quando o facho passa de frente.
    final giro = q % 48;
    final deFrente = giro >= 20 && giro < 24 || giro >= 44;
    px(fx - 1, galeria - 2, deFrente ? const Color(0xFFFFFFFF) : luz, 3, 2);
    px(fx - 2, galeria - 3, ferro, 5);
    px(fx - 1, galeria - 4, ferro, 3);
    px(fx, galeria - 5, ferro);

    // Facho de luz girando: vai para a esquerda, some, volta pela direita.
    final ly = galeria - 2;
    final alfaMax = noite ? 0.55 : 0.32;
    void facho(int sentido, double forca) {
      final comprimento = (cols * 0.36 * forca).round();
      for (var d = 2; d < comprimento; d++) {
        // Cone que abre e esmaece com a distância; o miolo é mais forte.
        final t = d / comprimento;
        final meia = (d * 0.28).round();
        final alfa = alfaMax * (1 - t * 0.8);
        px(fx + sentido * d, ly - meia, luz.withValues(alpha: alfa * 0.5), 1,
            meia * 2 + 2);
        final miolo = (meia * 0.4).round();
        px(fx + sentido * d, ly - miolo, luz.withValues(alpha: alfa * 0.6), 1,
            miolo * 2 + 2);
      }
    }
    // Brilho em volta da lanterna.
    px(fx - 2, galeria - 3, luz.withValues(alpha: noite ? 0.30 : 0.15), 5, 4);
    if (giro < 20) facho(-1, math.sin(math.pi * giro / 20));
    if (giro >= 24 && giro < 44) facho(1, math.sin(math.pi * (giro - 24) / 20));
  }

  /// Rua da cidade na chuva: prédios ao fundo, calçada molhada com poças e pessoas
  /// andando de guarda-chuva aberto. Desenho próprio, feito por código.
  void _cidade(_Px px, int cols, int linhas, int linhaChao, int q) {
    Color c(int dia, int noit) => Color(noite ? noit : dia);
    final longe = c(0xFF6F7B8D, 0xFF1C2333);
    final longeJanela = c(0xFF5B6678, 0xFF151A26);
    final cores = noite
        ? const [Color(0xFF2B303D), Color(0xFF3A3140), Color(0xFF2C3A3A), Color(0xFF3B3630)]
        : const [Color(0xFF8E7D72), Color(0xFFA7887A), Color(0xFF7D898C), Color(0xFF9A8F6E)];
    final janela = c(0xFF46566A, 0xFF141821);
    final janelaBrilho = c(0xFF7F92A6, 0xFF141821);
    // Luz das janelas mais fraca, para não brigar com o texto branco (pedido de 2026-12-01).
    const acesa = Color(0xFFB8914A);
    final calcada = c(0xFF878B92, 0xFF33373F);
    final junta = c(0xFF70747B, 0xFF272A31);
    final molhado = c(0xFFA9B3BF, 0xFF4A5262);
    final poca = c(0xFF5E6F84, 0xFF1A2232);
    final pocaClara = c(0xFFB9CADB, 0xFF5D6E86);
    final poste = c(0xFF2E3238, 0xFF15171B);
    final sombraPredio = c(0x33000000, 0x44000000);

    // Prédios distantes, com janelinhas (algumas acesas à noite).
    var x = 0;
    for (var i = 0; x < cols; i++) {
      final larg = 5 + (_sorteio(i, 61) * 6).floor();
      final topo = linhaChao - (linhas * 0.30 + _sorteio(i, 62) * linhas * 0.28).round();
      px(x, topo, longe, larg, linhaChao - topo);
      for (var y = topo + 2; y < linhaChao - 2; y += 3) {
        for (var k = x + 1; k < x + larg - 1; k += 2) {
          final acende = noite && _sorteio(k * 31 + y, 63) < 0.3;
          px(k, y, acende ? acesa.withValues(alpha: 0.7) : longeJanela);
        }
      }
      x += larg;
    }

    // Prédios da frente, com janelas, toldo listrado e porta no térreo.
    x = -3;
    for (var i = 0; x < cols; i++) {
      final larg = 13 + (_sorteio(i, 64) * 7).floor();
      final topo = linhaChao - (linhas * 0.34 + _sorteio(i, 65) * linhas * 0.18).round();
      final cor = cores[i % cores.length];
      px(x, topo, cor, larg, linhaChao - topo);
      px(x, topo, Color.lerp(cor, Colors.white, 0.18)!, larg);
      px(x + larg - 1, topo + 1, sombraPredio, 1, linhaChao - topo - 1);
      for (var y = topo + 2; y < linhaChao - 6; y += 4) {
        for (var k = x + 2; k < x + larg - 2; k += 4) {
          final acende = noite && y < linhaChao - 14 && _sorteio(k * 17 + y, 66) < 0.35;
          px(k, y, acende ? acesa : janela, 2, 2);
          if (!acende) px(k, y, janelaBrilho);
        }
      }
      // Térreo: toldo de loja listrado e uma porta.
      const toldos = [Color(0xFFC0463A), Color(0xFF3E7A5A), Color(0xFF3D5E9A)];
      final toldo = toldos[i % toldos.length];
      final ty = linhaChao - 5;
      for (var k = x + 1; k < x + larg - 1; k++) {
        px(k, ty, (k - x).isEven ? toldo : Color.lerp(toldo, Colors.white, noite ? 0.12 : 0.45)!);
        px(k, ty + 1, Color.lerp(toldo, Colors.black, 0.25)!);
      }
      px(x + larg ~/ 2 - 1, ty + 2, noite ? acesa.withValues(alpha: 0.35) : janela, 2, 3);
      x += larg;
    }

    // Calçada molhada, com juntas e brilho da água.
    px(0, linhaChao, calcada, cols, linhas - linhaChao);
    px(0, linhaChao, junta, cols);
    for (var y = linhaChao + 1; y < linhas; y++) {
      for (var k = 0; k < cols; k++) {
        if ((k + (y - linhaChao) * 2) % 7 == 0) px(k, y, junta);
        if (_sorteio(k * 13 + y, 67) < 0.06) px(k, y, molhado);
      }
    }

    // Poças com anéis das gotas caindo.
    for (var i = 0; i < 3; i++) {
      final cx = ((0.18 + i * 0.31 + _sorteio(i, 68) * 0.08) * cols).round();
      final cy = linhaChao + 2 + (i % 2) * 2;
      if (cy >= linhas) continue;
      px(cx - 4, cy, poca, 9);
      px(cx - 3, cy + 1, poca, 7);
      final anel = (q + i * 5) % 12;
      if (anel < 6) {
        final r = anel ~/ 2 + 1;
        px(cx - r, cy, pocaClara);
        px(cx + r, cy, pocaClara);
      }
    }

    // Postes de luz.
    for (var lx = (cols * 0.12).round(); lx < cols; lx += 34) {
      final alto = (linhas * 0.32).round().clamp(8, 16);
      px(lx, linhaChao - alto, poste, 1, alto + 1);
      px(lx - 1, linhaChao - alto, poste, 3);
      px(lx - 1, linhaChao - alto + 1, noite ? acesa : const Color(0xFFD9D4C0), 3);
      if (noite) {
        px(lx - 3, linhaChao - alto + 2, acesa.withValues(alpha: 0.18), 7, 3);
        px(lx - 2, linhaChao + 1, acesa.withValues(alpha: 0.22), 5, 2);
      }
    }

    // Pessoas de guarda-chuva, indo e voltando pela calçada.
    const guardaChuvas = [
      Color(0xFFD9443A), Color(0xFFF2B233), Color(0xFF3F74C9), Color(0xFF4FA36A),
      Color(0xFF8E5BBF), Color(0xFF2C2C34),
    ];
    const casacos = [
      Color(0xFF6B4A3A), Color(0xFF34506E), Color(0xFF7A7A6A), Color(0xFF8A3E3E),
      Color(0xFF3E5E4A),
    ];
    const pele = [Color(0xFFE8B98F), Color(0xFFB07A52), Color(0xFF7A4E32)];
    const calca = Color(0xFF2A2C34);
    Color tom(Color cor) => noite ? Color.lerp(cor, Colors.black, 0.45)! : cor;
    final pessoas = math.max(3, cols ~/ 20);
    for (var i = 0; i < pessoas; i++) {
      final sentido = i.isEven ? 1 : -1;
      final passo = 3 + i % 3;
      final volta = cols + 14;
      final inicio = (_sorteio(i, 69) * volta).floor();
      final x0 = ((inicio + sentido * (q ~/ passo)) % volta + volta) % volta - 7;
      final pe = math.min(linhas - 1, linhaChao + 2 + (i % 2) * 2);
      final andando = (q ~/ passo).isEven;
      final gc = tom(guardaChuvas[i % guardaChuvas.length]);
      final corPele = tom(pele[i % pele.length]);
      // Reflexo na calçada molhada.
      px(x0 - 1, pe + 1, gc.withValues(alpha: 0.35), 3);
      // Pernas: abertas e juntas, alternando.
      if (andando) {
        px(x0 - 1, pe, tom(calca));
        px(x0 + 1, pe, tom(calca));
      } else {
        px(x0, pe, tom(calca));
      }
      px(x0 - 1, pe - 1, tom(calca), 3);
      // Casaco e cabeça.
      px(x0 - 1, pe - 4, tom(casacos[i % casacos.length]), 3, 3);
      px(x0, pe - 5, corPele);
      // Mão e cabo do guarda-chuva na frente do corpo.
      px(x0 + sentido, pe - 3, corPele);
      px(x0 + sentido, pe - 6, const Color(0xFF2A2420), 1, 3);
      // Guarda-chuva aberto: cúpula com borda recortada.
      final gx = x0 + sentido;
      final borda = Color.lerp(gc, Colors.black, 0.3)!;
      for (var k = -3; k <= 3; k++) {
        px(gx + k, pe - 7, k.isEven ? borda : gc);
      }
      px(gx - 3, pe - 8, gc, 7);
      px(gx - 2, pe - 9, gc, 5);
      px(gx - 1, pe - 9, Color.lerp(gc, Colors.white, 0.3)!, 2);
      px(gx, pe - 10, borda);
    }
  }

  /// Barco de pesca de 22 pixels de largura, subindo, descendo e inclinando com as ondas.
  /// [linhaAgua] é a linha da água no meio do casco. Desenho próprio, feito por código.
  void _barcoPesca(_Px px, int bx, int linhaAgua, int q, Color mar, Color crista,
      Color espuma) {
    const largura = 22;
    final sobe = (1.5 * math.sin(q * 0.35)).round();
    final inclina = 1.4 * math.sin(q * 0.35 + 1.2);
    // Cada pixel do barco desce ou sobe conforme a coluna, para o barco inclinar.
    void p(int dx, int dy, Color cor, [int alt = 1]) {
      final y = linhaAgua - 3 + sobe + dy + (inclina * (dx - largura / 2) / (largura / 2)).round();
      px(bx + dx, y, cor, 1, alt);
    }

    const casco = Color(0xFFB8432F);
    const cascoSombra = Color(0xFF7E2B20);
    const faixa = Color(0xFFF2EEE4);
    const madeira = Color(0xFF5A3A26);
    const cabine = Color(0xFFE9E4D6);
    const cabineSombra = Color(0xFFB9B3A3);
    const vidro = Color(0xFF2B3A48);
    const teto = Color(0xFF2F5E7A);
    const mastro = Color(0xFF3A2A1E);
    const corda = Color(0xFF6B5A48);
    const bandeira = Color(0xFFF2B233);

    // Casco: proa (esquerda) mais alta, fundo estreito.
    for (var dx = 0; dx < largura; dx++) {
      final proa = dx < 3 ? 3 - dx : 0;
      p(dx, -1 - (proa > 0 ? 1 : 0), madeira);
      if (dx >= 1) p(dx, 0, faixa);
      if (dx >= 1 && dx <= largura - 2) p(dx, 1, casco);
      if (dx >= 3 && dx <= largura - 3) p(dx, 2, dx > largura - 7 ? cascoSombra : casco);
      if (dx >= 5 && dx <= largura - 5) p(dx, 3, cascoSombra);
    }
    // Cabine na popa (direita), com janela e teto azul.
    for (var dx = 13; dx <= 19; dx++) {
      p(dx, -5, dx == 19 ? cabineSombra : cabine, 4);
      p(dx, -6, teto);
    }
    p(12, -6, teto);
    p(20, -6, teto);
    p(15, -4, vidro);
    p(16, -4, vidro);
    p(17, -4, vidro);
    // Mastro com bandeira e cordas até a proa e até a cabine.
    for (var dy = -13; dy <= -2; dy++) {
      p(7, dy, mastro);
    }
    p(8, -13, bandeira);
    p(9, -13, bandeira);
    p(8, -12, bandeira);
    for (var k = 1; k < 6; k++) {
      p(7 - k, -13 + k * 2, corda);
      p(7 + k + 1, -13 + (k * 1.4).round(), corda);
    }

    // Água passando na frente do fundo do casco, com espuma batendo.
    for (var dx = -2; dx < largura + 3; dx++) {
      final h = ((math.sin((dx + q) * 0.7) + 1) * 0.8).round();
      final y = linhaAgua + 3 - h;
      px(bx + dx, y, mar, 1, h + 2);
      px(bx + dx, y, (dx + q ~/ 2) % 4 == 0 ? espuma : crista);
    }
  }

  /// Papai Noel no trenó puxado por 2 renas, indo para a direita (23 × 6 pixels).
  /// Desenho próprio, feito por código.
  void _treno(_Px px, int x, int y, int q) {
    const cores = {
      'r': Color(0xFFD62B2B), // roupa e gorro
      'W': Color(0xFFFFFFFF), // pompom, barba, borda do gorro
      'S': Color(0xFFF2C29B), // rosto
      'R': Color(0xFF8E1B1B), // trenó
      'Y': Color(0xFFE8B83A), // esqui dourado
      'b': Color(0xFF9C6B3F), // rena
      'a': Color(0xFF5E3F22), // chifre e pernas
      'k': Color(0xFF3A2A1A), // rédea
    };
    void desenha(List<String> linhas, int x0, int y0) {
      for (var j = 0; j < linhas.length; j++) {
        final l = linhas[j];
        for (var i = 0; i < l.length; i++) {
          final c = cores[l[i]];
          if (c != null) px(x0 + i, y0 + j, c);
        }
      }
    }

    // Sobe e desce devagar; as renas galopam (pernas alternam a cada 3 quadros).
    final onda = (q ~/ 8) % 4 == 0 ? 1 : 0;
    final galope = (q ~/ 3).isEven;
    const treno = [
      '...rW...',
      '..WrrW..',
      '..SWW...',
      'R.rrrr..',
      'RRRRRRR.',
      '.YYYYYYY',
    ];
    final rena = [
      '....a.',
      '....bb',
      'bbbbb.',
      'bbbb..',
      galope ? 'a..a..' : '.aa...',
    ];
    desenha(treno, x, y + onda);
    // Rédea do trenó até a primeira rena.
    for (var i = 7; i < 9; i++) {
      px(x + i, y + 3 + onda, cores['k']!);
    }
    desenha(rena, x + 9, y + 1 + onda);
    px(x + 15, y + 3 + onda, cores['k']!);
    desenha(rena, x + 16, y + (1 - onda));
  }

  /// Frio: montanhas nevadas, casas de madeira na encosta, pinheiros e neve caindo.
  void _neve(_Px px, int cols, int linhas, int linhaChao, int q) {
    final rocha = noite ? const Color(0xFF3A4458) : const Color(0xFF7D8A9C);
    final rochaEsc = noite ? const Color(0xFF2A3242) : const Color(0xFF5F6B7C);
    final neve = noite ? const Color(0xFFB9C6D8) : const Color(0xFFF4F8FC);
    final neveSombra = noite ? const Color(0xFF8E9CB2) : const Color(0xFFD3DEEA);
    // Montanhas com pico nevado.
    const picos = [(0.15, 30), (0.42, 38), (0.70, 32), (0.95, 26)];
    for (var x = 0; x < cols; x++) {
      var topo = linhaChao;
      var linhaNeve = linhaChao;
      var direita = false;
      for (final (f, h) in picos) {
        final pxPico = cols * f;
        final t = (linhaChao - h + (x - pxPico).abs() * 1.1).round();
        if (t < topo) {
          topo = t;
          linhaNeve = linhaChao - (h * 0.55).round();
          direita = x > pxPico;
        }
      }
      for (var y = topo; y < linhaChao; y++) {
        final cor = y < linhaNeve
            ? (direita ? neveSombra : neve)
            : (direita ? rochaEsc : rocha);
        px(x, y, cor);
      }
    }
    // Encosta nevada que sobe para a direita.
    int chao(int x) => (linhaChao - 4 - math.max(0, x - cols * 0.45) * 0.35).round();
    for (var x = 0; x < cols; x++) {
      for (var y = chao(x); y < linhas; y++) {
        px(x, y, _bayer[y % 4][x % 4] < 4 ? neveSombra : neve);
      }
    }
    // Pinheiros com neve.
    final pinho = noite ? const Color(0xFF1C2E26) : const Color(0xFF2E4A3A);
    for (var i = 0; i < 6; i++) {
      final x = (cols * (0.04 + i * 0.075)).round();
      final b = chao(x);
      final alto = 7 + (i % 3);
      px(x, b - 1, rochaEsc, 1, 2);
      for (var r = 0; r < alto; r++) {
        final meia = (alto - r) ~/ 2;
        px(x - meia, b - 2 - r, pinho, meia * 2 + 1);
        if (r.isEven) px(x - meia, b - 2 - r, neve, meia + 1);
      }
    }
    // Casas de madeira com telhado nevado, janela acesa e fumaça.
    final madeira = noite ? const Color(0xFF4A3020) : const Color(0xFF8A5A34);
    final madeiraEsc = noite ? const Color(0xFF33200F) : const Color(0xFF6A4224);
    for (var i = 0; i < 4; i++) {
      final hx = (cols * (0.55 + i * 0.11)).round();
      final base = chao(hx + 3) + 1;
      const w = 7, h = 5;
      px(hx, base - h, madeira, w, h);
      for (var y = base - h + 1; y < base; y += 2) {
        px(hx, y, madeiraEsc, w);
      }
      for (var k = 0; k < 4; k++) {
        px(hx - 1 + k, base - h - 1 - k, neve, w + 2 - 2 * k);
      }
      final luz = noite
          ? ((q ~/ 40 + i) % 7 == 0 ? const Color(0xFFFFB84D) : const Color(0xFFFFD27A))
          : const Color(0xFF3A2414);
      px(hx + 1, base - 3, luz, 2, 2);
      px(hx + 5, base - 3, madeiraEsc, 1, 3);
      px(hx + w - 2, base - h - 3, rochaEsc, 1, 2);
      for (var j = 0; j < 5; j++) {
        final idade = (q ~/ 3 + j * 6 + i * 5) % 24;
        px(hx + w - 2 + idade ~/ 6, base - h - 4 - idade,
            Color.fromARGB((150 - idade * 5).clamp(20, 150), 220, 225, 235));
      }
    }
    // Flocos de neve caindo devagar, balançando.
    final n = (cols * 0.5).round();
    for (var i = 0; i < n; i++) {
      final vel = 1 + i % 2;
      final y = ((_sorteio(i, 51) * linhas).floor() + (q * vel) ~/ 3) % linhas;
      final x = (_sorteio(i, 52) * cols + math.sin((q + i * 20) * 0.08) * 2).round();
      px(x, y, const Color(0xFFFFFFFF));
      if (i % 7 == 0) {
        px(x - 1, y, const Color(0x99FFFFFF));
        px(x + 1, y, const Color(0x99FFFFFF));
      }
    }
  }

  /// Nuvem em pixels: três "bolhas" com brilho em cima e sombra embaixo.
  void _nuvem(void Function(int, int, Color, [int, int]) px, int x0, int y0, int larg, int alto,
      List<Color> cor) {
    final r1 = alto * 0.55, r2 = alto * 0.75, r3 = alto * 0.5;
    final c1x = x0 + larg * 0.28, c2x = x0 + larg * 0.52, c3x = x0 + larg * 0.76;
    final baseY = y0 + alto;
    for (var y = y0 - 2; y <= baseY; y++) {
      for (var x = x0 - 1; x <= x0 + larg + 1; x++) {
        bool dentro(double cx, double cy, double r) =>
            (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r;
        final cy = baseY - alto * 0.35;
        final ok = y <= baseY &&
            (dentro(c1x, cy, r1) || dentro(c2x, cy - alto * 0.2, r2) || dentro(c3x, cy, r3) ||
                (y >= cy && y <= baseY && x >= c1x && x <= c3x));
        if (ok) {
          final corPixel = y >= baseY - 1
              ? cor[2]
              : (y <= cy - alto * 0.45 ? cor[0] : cor[1]);
          px(x, y, corPixel);
        }
      }
    }
  }

  @override
  bool shouldRepaint(PintorCeuPixel old) =>
      old.estado != estado ||
      old.noite != noite ||
      old.litoral != litoral ||
      old.alturaSol != alturaSol ||
      old.idadeLua != idadeLua ||
      old.paisagem != paisagem ||
      old.natal != natal;
}
