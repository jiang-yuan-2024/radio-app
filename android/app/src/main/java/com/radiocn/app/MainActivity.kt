package com.radiocn.app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform

/**
 * 应用只有这一个界面：内嵌一个 WebView，加载本机 Python 起的 HTTP 服务。
 * UI 和桌面版完全共用一套 static/，差别只在窗口壳和后台保活。
 */
class MainActivity : AppCompatActivity() {

    private lateinit var web: WebView
    private var port: Int = 0

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // 起 Python 服务。entry.start 内部会选空闲端口并开线程，返回端口号
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(applicationContext))
        }
        port = Python.getInstance()
            .getModule("entry")
            .callAttr("start", filesDir.absolutePath)
            .toInt()

        web = WebView(this).apply {
            setBackgroundColor(0xFF12100F.toInt())
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                // 网页里是 <audio> 自动播放，必须关掉手势限制
                mediaPlaybackRequiresUserGesture = false
                mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
                cacheMode = WebSettings.LOAD_DEFAULT
                // 去掉 WebView 标记，上游 CDN 对 "wv" 的 UA 更容易限流
                userAgentString = userAgentString.replace("; wv", "")
            }
            webViewClient = WebViewClient()
            webChromeClient = WebChromeClient()
            addJavascriptInterface(Bridge(), "AndroidRadio")
            loadUrl("http://127.0.0.1:$port/")
        }
        setContentView(web)

        PlaybackService.onCommand = { cmd ->
            runOnUiThread {
                if (cmd == "toggle") {
                    web.evaluateJavascript("window.__radioToggle&&window.__radioToggle()", null)
                }
            }
        }
        ContextCompat.startForegroundService(this, Intent(this, PlaybackService::class.java))

        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            ActivityCompat.requestPermissions(
                this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1
            )
        }
    }

    /** 网页 → 原生：通知栏显示当前电台 */
    inner class Bridge {
        @JavascriptInterface
        fun nowPlaying(name: String, playing: Boolean) {
            PlaybackService.update(this@MainActivity, name, playing)
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK && this::web.isInitialized && web.canGoBack()) {
            web.goBack()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }
}
