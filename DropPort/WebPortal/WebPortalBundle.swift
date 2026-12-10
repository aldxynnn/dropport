import Foundation

nonisolated enum WebPortalBundle {
    static func loadPortalHTMLData() -> Data {
        if let url = Bundle.main.url(forResource: "DropPortPortal", withExtension: "html"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        if let url = Bundle.main.url(forResource: "DropPortPortal", withExtension: "html", subdirectory: "WebPortal"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        return Data(fallbackHTML.utf8)
    }

    private static let fallbackHTML = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <title>DropPort</title>
      <style>
        body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; padding: 32px; color: #1d1d1f; background: #f5f5f7; }
        main { max-width: 480px; margin: 48px auto; background: #fff; border-radius: 16px; padding: 24px; }
      </style>
    </head>
    <body>
      <main>
        <h1>DropPort</h1>
        <p>The embedded portal asset could not be located in the app bundle. Rebuild the app target to bundle DropPortPortal.html.</p>
      </main>
    </body>
    </html>
    """
}
