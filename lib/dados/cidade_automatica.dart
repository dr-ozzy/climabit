import 'dart:math' as math;

import 'cidade.dart';
import 'localizacao.dart';
import 'municipios.dart';
import 'notificacoes.dart';
import 'preferencias.dart';
import 'repositorio.dart';

/// Diferença mínima (km) para considerar que a pessoa saiu de uma cidade para outra. A
/// localização é aproximada (erro de uns 2 km): sem isso, na divisa entre dois municípios
/// a cidade ficaria trocando a cada abertura.
const margemTrocaKm = 5.0;

/// Mais longe que isto da sede mais próxima: fora da área atendida (Brasil e Canadá).
const distanciaMaximaKm = 300.0;

double distanciaKm(double lat1, double lon1, double lat2, double lon2) {
  double rad(double g) => g * math.pi / 180;
  final a = math.pow(math.sin(rad(lat2 - lat1) / 2), 2) +
      math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(rad(lon2 - lon1) / 2), 2);
  return 2 * 6371 * math.asin(math.sqrt(a));
}

/// Cidade em que a pessoa chegou, ou nulo se continua onde estava na última conferência.
///
/// Compara com a última cidade localizada, e não com a mostrada: quem escolhe outra cidade
/// na lista continua vendo a escolhida enquanto não viajar.
Cidade? cidadeNova({
  required Municipios municipios,
  required double lat,
  required double lon,
  required Cidade mostrada,
  int? ultimaLocalizada,
}) {
  final perto = municipios.maisProximo(lat, lon);
  if (perto.geocode == ultimaLocalizada) return null;
  final dNova = distanciaKm(lat, lon, perto.latitude!, perto.longitude!);
  if (dNova > distanciaMaximaKm) return null;
  final antes = (ultimaLocalizada == null ? null : municipios.porGeocode(ultimaLocalizada)) ?? mostrada;
  if (antes != perto && antes.latitude != null && antes.longitude != null) {
    final dAntes = distanciaKm(lat, lon, antes.latitude!, antes.longitude!);
    if (dAntes - dNova < margemTrocaKm) return null;
  }
  return perto;
}

/// Passa a mostrar [c] (salva na lista se ainda não estiver). Os avisos vão junto, a não ser
/// que haja uma cidade fixa para eles.
Future<void> mostrarCidade(Preferencias prefs, Repositorio repo, Cidade c,
    {bool automatica = false}) async {
  final avisosAntes = prefs.cidadeDosAvisos;
  await prefs.mostrar(c, automatica: automatica);
  final escolhida = prefs.cidadeAtual;
  if (escolhida != repo.cidade) repo.trocarCidade(escolhida);
  if (prefs.algumAviso && prefs.cidadeDosAvisos != avisosAntes) {
    await Notificacoes.cidadeDosAvisosMudou();
  }
}

/// Confere onde o celular está e troca a cidade se a pessoa mudou de município. Devolve a
/// cidade nova quando trocou. Não pede permissão: sem ela, não faz nada.
Future<Cidade?> conferirCidade(Preferencias prefs, Repositorio repo) async {
  if (prefs.cidadeAutomatica != true || !await Localizacao.permitida()) return null;
  final double lat, lon;
  try {
    (lat, lon) = await Localizacao.obter();
  } on ErroLocalizacao {
    return null; // Localização desligada ou sem sinal: fica a cidade de antes.
  }
  final nova = cidadeNova(
    municipios: await Municipios.carregar(),
    lat: lat,
    lon: lon,
    mostrada: repo.cidade,
    ultimaLocalizada: prefs.ultimaLocalizada,
  );
  if (nova == null || prefs.cidadeAutomatica != true) return null;
  await prefs.definirUltimaLocalizada(nova);
  if (nova == repo.cidade) return null;
  await mostrarCidade(prefs, repo, nova, automatica: true);
  return nova;
}
