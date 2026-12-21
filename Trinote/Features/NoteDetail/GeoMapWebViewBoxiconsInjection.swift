import WebKit

/// Injects Boxicons codepoint lookup and embedded font for geo map marker icons in WKWebView.
enum GeoMapWebViewBoxiconsInjection {
    static func inject(into userContentController: WKUserContentController) {
        if let script = makeCodepointsUserScript() {
            userContentController.addUserScript(script)
        }
        if let fontScript = makeFontUserScript() {
            userContentController.addUserScript(fontScript)
            Log.geoMap.info("[markers] injected boxicons font into WKWebView")
        }
        userContentController.addUserScript(makeIconPackUserScript())
    }

    /// The server's icon pack prefixes (so a marker like `bx3 bx-star` isn't drawn with the bundled Boxicons glyph of
    /// the same name), and the helper that adds a stylesheet for the packs' icons once.
    private static func makeIconPackUserScript() -> WKUserScript {
        let prefixes = IconPackRegistry.shared.prefixes
        let prefixesJSON = (try? JSONEncoder().encode(prefixes)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let source = """
        window.__TRINOTE_ICON_PACK_PREFIXES__=\(prefixesJSON);
        window.__trinoteAddIconStyles=function(css){
          if(!css)return;
          var added=window.__trinoteAddedIconStyles||(window.__trinoteAddedIconStyles={});
          if(added[css])return;
          added[css]=true;
          var style=document.createElement('style');
          style.textContent=css;
          (document.head||document.documentElement).appendChild(style);
        };
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// JavaScript that adds the stylesheet for the pack icons among `iconClasses` (markers and tracks), to run before
    /// they are drawn; `""` when none is a pack icon.
    static func iconPackStylesScript(forIconClasses iconClasses: [String]) -> String {
        let css = TriliumInlineIconStyles.packCSS(forIconClasses: iconClasses)
        guard !css.isEmpty,
              let data = try? JSONEncoder().encode(css),
              let literal = String(data: data, encoding: .utf8)
        else { return "" }
        return "try{window.__trinoteAddIconStyles&&window.__trinoteAddIconStyles(\(literal));}catch(e){}\n"
    }

    private static func makeCodepointsUserScript() -> WKUserScript? {
        var parts: [String] = []
        parts.reserveCapacity(BoxiconsCatalog.codepoints.count)
        for (key, value) in BoxiconsCatalog.codepoints {
            let escaped = key
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            parts.append("\"\(escaped)\":\(value)")
        }
        guard !parts.isEmpty else { return nil }
        let source = "window.__TRINOTE_BOXICONS__={\(parts.joined(separator: ","))};"
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    /// Embeds boxicons.ttf as a data URL so canvas/SVG can use it without file:// font fetches (which fail in WKWebView).
    private static func makeFontUserScript() -> WKUserScript? {
        let fontURL =
            Bundle.main.url(forResource: "boxicons", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "boxicons", withExtension: "ttf")
        guard let fontURL, let fontData = try? Data(contentsOf: fontURL) else {
            Log.geoMap.error("[markers] boxicons.ttf missing — geo map marker icons will not render in WebView")
            return nil
        }

        let base64 = fontData.base64EncodedString()
        let source = """
        (function(){
          var b64='\(base64)';
          window.__TRINOTE_BOXICONS_FONT_READY__=(async function(){
            try{
              var css="@font-face{font-family:'boxicons';src:url('data:font/ttf;base64,"+b64+"') format('truetype');font-weight:normal;font-style:normal;}";
              var style=document.createElement('style');
              style.textContent=css;
              (document.head||document.documentElement).appendChild(style);
              if(window.FontFace&&document.fonts){
                var face=new FontFace('boxicons',"url('data:font/ttf;base64,"+b64+"')");
                var loaded=await face.load();
                document.fonts.add(loaded);
              }
              if(document.fonts&&document.fonts.ready){await document.fonts.ready;}
              var sample=String.fromCodePoint(0xeb58);
              window.__TRINOTE_BOXICONS_FONT_LOADED__=!!(document.fonts&&document.fonts.check&&document.fonts.check("16px boxicons",sample));
            }catch(e){
              window.__TRINOTE_BOXICONS_FONT_LOADED__=false;
              window.__TRINOTE_BOXICONS_FONT_ERROR__=String(e&&e.message?e.message:e);
            }
          })();
        })();
        """
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }
}
