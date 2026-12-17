package dev.beyondtv.beyond_tv

import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.PixelCopy
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.zip.CRC32

class MainActivity : FlutterActivity() {
    /** Comprime as capturas uma de cada vez, sem criar uma thread por quadro. */
    private val compressor = Executors.newSingleThreadExecutor()

    /**
     * Assinatura da última imagem devolvida, para o controle ao vivo pular a
     * tela parada. Só é usada na thread do [compressor].
     */
    private var lastSignature: Long? = null

    /** Reaproveitado entre quadros para não alocar a tela a cada captura. */
    private var pixelBuffer: ByteBuffer? = null

    override fun onDestroy() {
        compressor.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCREENSHOT_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "capture") {
                    val maxWidth = call.argument<Int>("maxWidth") ?: DEFAULT_MAX_WIDTH
                    val skipIfUnchanged = call.argument<Boolean>("skipIfUnchanged") ?: false
                    captureScreen(maxWidth, skipIfUnchanged, result)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_CHANNEL)
            .setMethodCallHandler { call, result -> handleSystem(call, result) }
        val remoteInput = RemoteInput(this, flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RemoteInput.CHANNEL)
            .setMethodCallHandler { call, result -> remoteInput.handle(call, result) }
    }

    private fun handleSystem(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getStatus" -> result.success(
                    mapOf(
                        "startOnBoot" to SystemSupport.startOnBoot(this),
                        "canDrawOverlays" to Settings.canDrawOverlays(this),
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "kioskEnabled" to SystemSupport.kioskEnabled(this),
                        "isDefaultLauncher" to SystemSupport.isDefaultLauncher(this),
                    )
                )
                "setStartOnBoot" -> {
                    SystemSupport.setStartOnBoot(this, call.argument<Boolean>("enabled") ?: true)
                    result.success(null)
                }
                "setKioskEnabled" -> {
                    SystemSupport.setKioskEnabled(this, call.argument<Boolean>("enabled") ?: false)
                    result.success(null)
                }
                "openOverlaySettings" -> result.success(
                    openSettings(
                        Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        ),
                        null
                    )
                )
                "openHomeSettings" -> result.success(
                    openSettings(Intent(Settings.ACTION_HOME_SETTINGS), Intent(Settings.ACTION_SETTINGS))
                )
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("system_failed", e.message, null)
        }
    }

    /** Abre [primary]; sem a tela, tenta [fallback]. `false` se nenhuma existir. */
    private fun openSettings(primary: Intent, fallback: Intent?): Boolean {
        for (intent in listOfNotNull(primary, fallback)) {
            try {
                startActivity(intent)
                return true
            } catch (e: ActivityNotFoundException) {
                // Algumas TVs não têm essa tela; tenta a próxima.
            }
        }
        return false
    }

    /**
     * Captura a tela e devolve um JPEG.
     *
     * O Flutter desenha tudo (inclusive a WebView e o vídeo, como texturas)
     * numa SurfaceView, que é uma camada separada da janela: copiar a janela
     * sai preto. Por isso copia a própria SurfaceView. Se mesmo assim vier
     * preto e houver uma WebView, desenha a WebView direto.
     *
     * O `PixelCopy` já reduz a imagem ao tamanho do bitmap de destino, na GPU:
     * não aloca a tela inteira (33 MB numa TV 4K) a cada quadro do controle
     * ao vivo nem reduz na CPU depois.
     *
     * Com [skipIfUnchanged], responde [UNCHANGED] se a tela está igual à da
     * última imagem devolvida: não comprime nem envia nada.
     */
    private fun captureScreen(maxWidth: Int, skipIfUnchanged: Boolean, result: MethodChannel.Result) {
        val surface = findView(window.decorView) { it is SurfaceView && it.isShown } as SurfaceView?
        val source: View = surface ?: window.decorView
        if (source.width <= 0 || source.height <= 0) {
            result.error("capture_failed", "Tela sem tamanho", null)
            return
        }
        val bitmap: Bitmap
        try {
            val (width, height) = targetSize(source.width, source.height, maxWidth)
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        } catch (e: Exception) {
            result.error("capture_failed", e.message, null)
            return
        }
        val onCopied = PixelCopy.OnPixelCopyFinishedListener { status ->
            when {
                status != PixelCopy.SUCCESS -> {
                    bitmap.recycle()
                    captureWebView(maxWidth, skipIfUnchanged, result, "PixelCopy: $status")
                }
                isMostlyBlack(bitmap) && hasWebView() -> {
                    bitmap.recycle()
                    captureWebView(maxWidth, skipIfUnchanged, result, "cópia preta")
                }
                // Tela escura de verdade (ex.: "Aguardando conteúdo").
                else -> compressInBackground(bitmap, maxWidth, skipIfUnchanged, result)
            }
        }
        try {
            when {
                surface != null -> PixelCopy.request(surface, bitmap, onCopied, Handler(Looper.getMainLooper()))
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O ->
                    PixelCopy.request(window, bitmap, onCopied, Handler(Looper.getMainLooper()))
                else -> {
                    bitmap.recycle()
                    captureWebView(maxWidth, skipIfUnchanged, result, "sem SurfaceView")
                }
            }
        } catch (e: Exception) {
            bitmap.recycle()
            captureWebView(maxWidth, skipIfUnchanged, result, e.message ?: "erro")
        }
    }

    private fun findWebView(): View? =
        findView(window.decorView) { it is WebView && it.width > 0 && it.height > 0 }

    private fun hasWebView(): Boolean = findWebView() != null

    /** Reserva: desenha a WebView visível num bitmap. */
    private fun captureWebView(
        maxWidth: Int,
        skipIfUnchanged: Boolean,
        result: MethodChannel.Result,
        reason: String,
    ) {
        val webView = findWebView()
        if (webView == null) {
            result.error("capture_failed", "Captura falhou ($reason) e não há site na tela", null)
            return
        }
        try {
            val (width, height) = targetSize(webView.width, webView.height, maxWidth)
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.scale(width.toFloat() / webView.width, height.toFloat() / webView.height)
            webView.draw(canvas)
            compressInBackground(bitmap, maxWidth, skipIfUnchanged, result)
        } catch (e: Exception) {
            result.error("capture_failed", e.message, null)
        }
    }

    /** [width] x [height] reduzido para caber em [maxWidth], na mesma proporção. */
    private fun targetSize(width: Int, height: Int, maxWidth: Int): Pair<Int, Int> {
        if (maxWidth <= 0 || width <= maxWidth) return Pair(width, height)
        val scaledHeight = Math.round(height * maxWidth.toFloat() / width)
        return Pair(maxWidth, Math.max(scaledHeight, 1))
    }

    /** Primeira view da árvore de [root] que satisfaz [match]. */
    private fun findView(root: View, match: (View) -> Boolean): View? {
        if (match(root)) return root
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                findView(root.getChildAt(i), match)?.let { return it }
            }
        }
        return null
    }

    /** Amostra uma grade de pixels: tela preta (ou quase) é falha de captura. */
    private fun isMostlyBlack(bitmap: Bitmap): Boolean {
        val steps = 16
        for (i in 1 until steps) {
            for (j in 1 until steps) {
                val pixel = bitmap.getPixel(bitmap.width * i / steps, bitmap.height * j / steps)
                val r = (pixel shr 16) and 0xFF
                val g = (pixel shr 8) and 0xFF
                val b = pixel and 0xFF
                if (r + g + b > 30) return false
            }
        }
        return true
    }

    /** Reduz e comprime fora da thread principal; responde na thread principal. */
    private fun compressInBackground(
        bitmap: Bitmap,
        maxWidth: Int,
        skipIfUnchanged: Boolean,
        result: MethodChannel.Result,
    ) {
        try {
            compressor.execute {
                val outcome: Result<Any> = try {
                    val signature = signatureOf(bitmap)
                    if (skipIfUnchanged && signature == lastSignature) {
                        bitmap.recycle()
                        Result.success(UNCHANGED)
                    } else {
                        val bytes = scaleAndCompress(bitmap, maxWidth)
                        lastSignature = signature
                        Result.success(bytes)
                    }
                } catch (e: Exception) {
                    if (!bitmap.isRecycled) bitmap.recycle()
                    Result.failure(e)
                }
                runOnUiThread {
                    outcome.fold(
                        onSuccess = { value -> result.success(value) },
                        onFailure = { e ->
                            result.error("capture_failed", e.message ?: "erro ao comprimir a imagem", null)
                        },
                    )
                }
            }
        } catch (e: RejectedExecutionException) {
            // A activity está fechando.
            bitmap.recycle()
            result.error("capture_failed", "App fechando", null)
        }
    }

    /**
     * CRC32 dos pixels mais as dimensões: barato (o bitmap já vem reduzido
     * pelo PixelCopy) perto de comprimir um JPEG.
     */
    private fun signatureOf(bitmap: Bitmap): Long {
        val size = bitmap.byteCount
        var buffer = pixelBuffer
        if (buffer == null || buffer.capacity() != size) {
            buffer = ByteBuffer.allocate(size)
            pixelBuffer = buffer
        }
        buffer!!.clear()
        bitmap.copyPixelsToBuffer(buffer)
        val crc = CRC32()
        crc.update(buffer.array(), buffer.arrayOffset(), size)
        return (crc.value shl 32) xor (bitmap.width.toLong() shl 16) xor bitmap.height.toLong()
    }

    private fun scaleAndCompress(bitmap: Bitmap, maxWidth: Int): ByteArray {
        var scaled = bitmap
        try {
            if (maxWidth > 0 && bitmap.width > maxWidth) {
                val newHeight = Math.round(bitmap.height * maxWidth.toFloat() / bitmap.width)
                scaled = Bitmap.createScaledBitmap(bitmap, maxWidth, Math.max(newHeight, 1), true)
            }
            val out = ByteArrayOutputStream()
            if (!scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)) {
                throw IllegalStateException("compress retornou false")
            }
            return out.toByteArray()
        } finally {
            if (scaled !== bitmap) scaled.recycle()
            bitmap.recycle()
        }
    }

    companion object {
        private const val SCREENSHOT_CHANNEL = "beyond_tv/screenshot"
        private const val SYSTEM_CHANNEL = "beyond_tv/system"
        private const val DEFAULT_MAX_WIDTH = 1280
        private const val JPEG_QUALITY = 70

        /** Resposta ao Dart quando a tela não mudou (`PlatformScreenCapturer.unchanged`). */
        private const val UNCHANGED = "unchanged"
    }
}
