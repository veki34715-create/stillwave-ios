import SwiftUI
import WebKit
import UIKit

struct WebView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsInlineMediaPlayback = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.websiteDataStore = .default()

        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "stillwave")
        ucc.addUserScript(WKUserScript(source: WebView.bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController = ucc

        let bg = UIColor(red: 12.0 / 255.0, green: 14.0 / 255.0, blue: 18.0 / 255.0, alpha: 1)
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.isOpaque = false
        wv.backgroundColor = bg
        wv.scrollView.backgroundColor = bg
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.keyboardDismissMode = .none
        wv.scrollView.bounces = false
        wv.scrollView.alwaysBounceVertical = false
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsLinkPreview = false
        wv.contentMode = .scaleToFill
        context.coordinator.webView = wv
        context.coordinator.startURL = url
        PlayerBridge.shared.attach(wv)
        wv.load(URLRequest(url: url))
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.startURL != url {
            context.coordinator.startURL = url
            uiView.load(URLRequest(url: url))
        }
    }

    static let bridgeJS = #"""
    (function () {
      if (window.StillwaveAndroid) return;
      function post(msg) {
        try { window.webkit.messageHandlers.stillwave.postMessage(msg); } catch (e) {}
      }
      window.StillwaveAndroid = {
        setPlaying: function (playing, title, artist, artwork, durationMs, positionMs) {
          post({
            type: 'setPlaying',
            playing: !!playing,
            title: String(title || ''),
            artist: String(artist || ''),
            artwork: String(artwork || ''),
            durationMs: Number(durationMs) || 0,
            positionMs: Number(positionMs) || 0
          });
        },
        setPosition: function (positionMs, durationMs) {
          post({
            type: 'setPosition',
            positionMs: Number(positionMs) || 0,
            durationMs: Number(durationMs) || 0
          });
        },
        retry: function () {}
      };
    })();
    """#

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        var startURL: URL?
        private var retries = 0

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "stillwave" {
                PlayerBridge.shared.handle(message.body)
            }
        }

        private func isLocal(_ url: URL) -> Bool {
            let host = url.host?.lowercased() ?? ""
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = u.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                if isLocal(u) {
                    decisionHandler(.allow)
                    return
                }
                let mainFrame = navigationAction.targetFrame?.isMainFrame ?? false
                if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil || mainFrame {
                    UIApplication.shared.open(u, options: [:], completionHandler: nil)
                    decisionHandler(.cancel)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            if scheme == "about" || scheme == "blob" || scheme == "data" || scheme == "file" {
                decisionHandler(.allow)
                return
            }
            if UIApplication.shared.canOpenURL(u) {
                UIApplication.shared.open(u, options: [:], completionHandler: nil)
            }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let u = navigationAction.request.url {
                if isLocal(u) {
                    webView.load(navigationAction.request)
                } else {
                    UIApplication.shared.open(u, options: [:], completionHandler: nil)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            retries = 0
        }

        private func retryLoad(_ webView: WKWebView) {
            guard retries < 20, let u = startURL else { return }
            retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak webView] in
                webView?.load(URLRequest(url: u))
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            retryLoad(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            retryLoad(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let u = startURL { webView.load(URLRequest(url: u)) }
        }
    }
}
