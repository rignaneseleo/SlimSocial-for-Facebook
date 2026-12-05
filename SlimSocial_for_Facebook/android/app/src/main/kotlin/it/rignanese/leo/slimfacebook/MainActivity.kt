package it.rignanese.leo.slimfacebook

import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.webviewflutter.WebViewFlutterAndroidExternalApi

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WEBAUTHN_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "enableForBrowser") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val identifier = (call.arguments as? Number)?.toLong()
                val webView = identifier?.let {
                    WebViewFlutterAndroidExternalApi.getWebView(flutterEngine, it)
                }
                // WebAuthn (passkeys) is off in a WebView by default. Browser
                // mode lets the page's origin reach Android Credential Manager,
                // which needs CREDENTIAL_MANAGER_SET_ORIGIN in the manifest.
                // Older WebView versions lack the feature: report false.
                if (webView == null ||
                    !WebViewFeature.isFeatureSupported(WebViewFeature.WEB_AUTHENTICATION)
                ) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                WebSettingsCompat.setWebAuthenticationSupport(
                    webView.settings,
                    WebSettingsCompat.WEB_AUTHENTICATION_SUPPORT_FOR_BROWSER,
                )
                result.success(true)
            }
    }

    private companion object {
        const val WEBAUTHN_CHANNEL = "slimsocial/webauthn"
    }
}
