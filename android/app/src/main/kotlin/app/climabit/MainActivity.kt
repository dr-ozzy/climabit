package app.climabit

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Localização aproximada usando só o Android (sem Google Play Services).
 * A posição é devolvida ao app e não é guardada nem enviada para fora do aparelho.
 */
class MainActivity : FlutterActivity() {
    private var pendente: MethodChannel.Result? = null
    private val codigoPermissao = 7

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tempo_oficial/localizacao")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "obter" -> obter(result)
                    "temPermissao" -> result.success(temPermissao())
                    else -> result.notImplemented()
                }
            }
        Atualizacao.registrar(flutterEngine.dartExecutor.binaryMessenger, this)
        // Abre a tela do app nas configurações do Android (bateria, notificações).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tempo_oficial/sistema")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "abrirDetalhesDoApp" -> {
                        val i = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            android.net.Uri.fromParts("package", packageName, null),
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        result.success(runCatching { startActivity(i) }.isSuccess)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun temPermissao() =
        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    private fun obter(result: MethodChannel.Result) {
        if (temPermissao()) {
            buscar(result)
            return
        }
        pendente?.error("cancelada", "Novo pedido de localização", null)
        pendente = result
        requestPermissions(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION), codigoPermissao)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != codigoPermissao) return
        val r = pendente ?: return
        pendente = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            buscar(r)
        } else {
            r.error("negada", "Permissão de localização negada", null)
        }
    }

    @Suppress("MissingPermission")
    private fun buscar(result: MethodChannel.Result) {
        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val provedores = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) add(LocationManager.FUSED_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.GPS_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }.filter { runCatching { lm.isProviderEnabled(it) }.getOrDefault(false) }

        if (provedores.isEmpty()) {
            result.error("desligada", "A localização do aparelho está desligada", null)
            return
        }

        // Posição já conhecida pelo aparelho: até 5 minutos serve direto (quem viaja de carro
        // muda de cidade em pouco tempo); até 30 minutos, só se não houver sinal agora.
        val recente = provedores
            .mapNotNull { runCatching { lm.getLastKnownLocation(it) }.getOrNull() }
            .filter { System.currentTimeMillis() - it.time < 30 * 60 * 1000 }
            .maxByOrNull { it.time }
        if (recente != null && System.currentTimeMillis() - recente.time < 5 * 60 * 1000) {
            result.success(mapa(recente))
            return
        }

        var respondido = false
        val responder: (Location?) -> Unit = { nova ->
            if (!respondido) {
                respondido = true
                val loc = nova ?: recente
                if (loc != null) result.success(mapa(loc))
                else result.error("sem_sinal", "Não foi possível obter a localização", null)
            }
        }
        val fila = provedores.filter { it != LocationManager.PASSIVE_PROVIDER }
        if (fila.isEmpty()) {
            result.error("desligada", "A localização do aparelho está desligada", null)
            return
        }
        pedirATodos(lm, fila) { responder(it) }
    }

    /// Pede a posição à rede e ao GPS ao mesmo tempo. Vale a primeira que chegar; as outras
    /// buscas são canceladas. Sem resposta em 20 segundos, devolve nulo.
    @Suppress("MissingPermission")
    private fun pedirATodos(lm: LocationManager, fila: List<String>, fim: (Location?) -> Unit) {
        val principal = Handler(Looper.getMainLooper())
        val cancelamentos = mutableListOf<() -> Unit>()
        var terminou = false
        var faltam = fila.size

        fun terminar(loc: Location?) {
            if (terminou) return
            terminou = true
            principal.removeCallbacksAndMessages(null)
            cancelamentos.forEach { c -> runCatching { c() } }
            fim(loc)
        }
        // Um provedor sem posição não encerra a busca: espera os outros.
        fun recebeu(loc: Location?) {
            if (loc != null) {
                terminar(loc)
            } else {
                faltam--
                if (faltam == 0) terminar(null)
            }
        }

        principal.postDelayed({ terminar(null) }, 20_000)
        for (provedor in fila) {
            if (terminou) break
            val pedido = runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val cancelar = CancellationSignal()
                    cancelamentos.add { cancelar.cancel() }
                    lm.getCurrentLocation(provedor, cancelar, mainExecutor) { recebeu(it) }
                } else {
                    val ouvinte = object : android.location.LocationListener {
                        override fun onLocationChanged(l: Location) = recebeu(l)
                        // No Android 10 e anteriores estes três são obrigatórios.
                        @Deprecated("Deprecated in Java")
                        override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
                        override fun onProviderEnabled(p: String) {}
                        override fun onProviderDisabled(p: String) {}
                    }
                    cancelamentos.add { lm.removeUpdates(ouvinte) }
                    @Suppress("DEPRECATION")
                    lm.requestSingleUpdate(provedor, ouvinte, Looper.getMainLooper())
                }
            }
            if (pedido.isFailure) recebeu(null)
        }
    }

    private fun mapa(l: Location) = mapOf("lat" to l.latitude, "lon" to l.longitude)
}
