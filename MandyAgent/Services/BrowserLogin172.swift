import Foundation
import WebKit

// Ronde172 — Autofill login native dari Browser Vault.
// Kredensial dibaca dari Keychain di lapisan native dan
// diinjeksi langsung ke field form; nilai tidak melewati
// model, hasil tool, log, atau trace. Hasil tool hanya
// domain + status. Persetujuan user ditegakkan sebelum
// dispatch (mandatory confirmation / aturan autoApprove
// eksplisit user di vault).

extension BrowserSessionStore {

    func executeBrowserLogin172(
        args: [String: Any]
    ) async -> (String, Bool) {
        let rawTarget = (args["url"] as? String)
            ?? (args["domain"] as? String) ?? ""
        guard let domain = BrowserVault172.normalizeDomain(rawTarget)
        else {
            return ("VAULT_DOMAIN_INVALID172: domain/URL login "
                + "tidak valid; sebut domain persis, mis. github.com.",
                true)
        }
        guard let credential = BrowserVault172.credential(
            forDomain: domain) else {
            recordAgentLog(tool: "browser_login",
                summary: "Vault kosong untuk \(domain)",
                succeeded: false)
            return ("VAULT_NO_CREDENTIAL172: belum ada login "
                + "tersimpan untuk \(domain). Minta user menyimpan "
                + "sekali lewat Website & AI Lokal > Vault Login "
                + "(domain, username, password di UI aman aplikasi). "
                + "JANGAN minta password di chat. Sesudah tersimpan, "
                + "panggil browser_login lagi.", true)
        }
        // URL login: argumen url bila host persis domain,
        // selain itu https://domain/login.
        var loginURL = "https://\(domain)/login"
        if let rawURL = args["url"] as? String,
           let url = URL(string: rawURL),
           url.scheme?.lowercased() == "https",
           BrowserVault172.hostMatches(host: url.host, domain: domain) {
            loginURL = url.absoluteString
        }
        let (resolvedTab, tabErr) = resolveTargetTab(
            args["tab_id"] as? String)
        guard let tab = resolvedTab else {
            return (tabErr ?? "TAB_ID_INVALID", true)
        }
        currentAgentActionLabel = "Login otomatis ke \(domain)…"
        tab.load(loginURL)
        await tab.waitForPageReadyAndSettled(
            navigationTimeoutMs: 12_000, settleQuietMs: 500)

        // Anti-phishing: host halaman akhir harus persis domain.
        guard BrowserVault172.hostMatches(
            host: tab.webViewInstance?.url?.host, domain: domain)
        else {
            recordAgentLog(tool: "browser_login",
                summary: "Host tidak cocok untuk \(domain)",
                succeeded: false)
            return ("VAULT_HOST_MISMATCH172: halaman akhir bukan "
                + "\(domain) persis; autofill dibatalkan demi "
                + "keamanan. submitted: false", true)
        }

        let probe = await tab.evalJSString(Self.loginProbeJS172)
        if probe.contains("\"already\"") {
            recordAgentLog(tool: "browser_login",
                summary: "Sudah login di \(domain)", succeeded: true)
            return ("LOGIN_ALREADY172: sesi \(domain) sudah login; "
                + "lanjutkan tugas asal. Halaman: \(tab.urlString)",
                false)
        }
        guard probe.contains("\"form\"") else {
            recordAgentLog(tool: "browser_login",
                summary: "Form login tidak ditemukan \(domain)",
                succeeded: false)
            return ("LOGIN_FORM_NOT_FOUND172: form login tidak "
                + "terdeteksi di \(domain). Baca halaman dengan "
                + "browser_read_dom; bila perlu user Ambil Alih "
                + "hanya untuk langkah ini. submitted: false", true)
        }

        // Injeksi native: nilai dari Keychain langsung ke field.
        let userJSON = Self.jsonLiteral172(credential.username)
        let passJSON = Self.jsonLiteral172(credential.password)
        let fillJS = Self.loginFillJS172(
            usernameJSON: userJSON, passwordJSON: passJSON)
        let filled = await tab.evalJSString(fillJS)
        guard filled.contains("\"filled\"") else {
            recordAgentLog(tool: "browser_login",
                summary: "Autofill gagal \(domain)", succeeded: false)
            return ("LOGIN_AUTOFILL_FAILED172: field login "
                + "\(domain) tidak bisa diisi otomatis. Minta user "
                + "Ambil Alih hanya untuk langkah ini. "
                + "submitted: false", true)
        }
        await tab.waitForPageReadyAndSettled(
            navigationTimeoutMs: 12_000, settleQuietMs: 600)
        // Beri waktu redirect pasca-submit.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await tab.waitForPageReadyAndSettled(
            navigationTimeoutMs: 8_000, settleQuietMs: 500)

        let outcome = await tab.evalJSString(Self.loginOutcomeJS172)
        if outcome.contains("\"captcha\"") {
            recordAgentLog(tool: "browser_login",
                summary: "Captcha di \(domain)", succeeded: false)
            return ("LOGIN_CAPTCHA172: \(domain) meminta "
                + "CAPTCHA. Browser tetap terbuka; minta user "
                + "Ambil Alih hanya menyelesaikan CAPTCHA, lalu "
                + "Serahkan agar tugas dilanjutkan.", true)
        }
        if outcome.contains("\"two_factor\"") {
            recordAgentLog(tool: "browser_login",
                summary: "2FA di \(domain)", succeeded: false)
            return ("LOGIN_2FA172: kredensial \(domain) diterima, "
                + "situs meminta verifikasi dua langkah. Browser "
                + "tetap terbuka; minta user Ambil Alih hanya "
                + "memasukkan kode 2FA, lalu Serahkan agar tugas "
                + "dilanjutkan.", true)
        }
        if outcome.contains("\"still_login\"") {
            recordAgentLog(tool: "browser_login",
                summary: "Login ditolak \(domain)", succeeded: false)
            return ("LOGIN_REJECTED172: \(domain) menolak login "
                + "(kredensial salah/kedaluwarsa atau verifikasi "
                + "tambahan). Minta user memperbarui kredensial di "
                + "Vault Login; jangan minta password di chat.", true)
        }
        recordAgentLog(tool: "browser_login",
            summary: "Login sukses \(domain)", succeeded: true)
        return ("LOGIN_OK172: login \(domain) sebagai "
            + "\(BrowserVault172.maskedUsername(credential.username)) "
            + "berhasil. Lanjutkan tugas asal otomatis. "
            + "Halaman: \(tab.urlString)", false)
    }

    static func jsonLiteral172(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: [value]),
              let raw = String(data: data, encoding: .utf8),
              raw.count >= 2
        else { return "\"\"" }
        return String(raw.dropFirst().dropLast())
    }

    // MARK: - Skrip deteksi (tanpa kredensial)

    static let loginProbeJS172 = """
    (function(){
      var pw=document.querySelector('input[type="password"]');
      if(pw) return JSON.stringify({state:"form"});
      var t=(document.body?document.body.innerText:"").toLowerCase();
      if(t.indexOf("sign out")>=0||t.indexOf("log out")>=0
         ||t.indexOf("keluar")>=0)
        return JSON.stringify({state:"already"});
      return JSON.stringify({state:"unknown"});
    })()
    """

    static let loginOutcomeJS172 = """
    (function(){
      var html=document.documentElement.innerHTML.toLowerCase();
      var t=(document.body?document.body.innerText:"").toLowerCase();
      if(html.indexOf("captcha")>=0||html.indexOf("hcaptcha")>=0
         ||html.indexOf("recaptcha")>=0)
        return JSON.stringify({state:"captcha"});
      if(t.indexOf("two-factor")>=0||t.indexOf("two factor")>=0
         ||t.indexOf("verification code")>=0
         ||t.indexOf("kode verifikasi")>=0
         ||document.querySelector('input[autocomplete="one-time-code"]'))
        return JSON.stringify({state:"two_factor"});
      if(document.querySelector('input[type="password"]'))
        return JSON.stringify({state:"still_login"});
      return JSON.stringify({state:"ok"});
    })()
    """

    static func loginFillJS172(usernameJSON: String,
                               passwordJSON: String) -> String {
        """
        (function(){
          var u=\(usernameJSON), p=\(passwordJSON);
          function setVal(el,v){
            if(!el) return false;
            var proto=Object.getPrototypeOf(el);
            var desc=Object.getOwnPropertyDescriptor(proto,"value");
            if(desc&&desc.set) desc.set.call(el,v); else el.value=v;
            el.dispatchEvent(new Event("input",{bubbles:true}));
            el.dispatchEvent(new Event("change",{bubbles:true}));
            return true;
          }
          var pw=document.querySelector('input[type="password"]');
          if(!pw) return JSON.stringify({state:"no_password_field"});
          var form=pw.form||document;
          var user=form.querySelector(
            'input[autocomplete="username"],input[type="email"],'
            +'input[name*="user" i],input[name*="login" i],'
            +'input[name*="email" i],input[type="text"]');
          setVal(user,u);
          if(!setVal(pw,p))
            return JSON.stringify({state:"fill_failed"});
          var btn=form.querySelector(
            'button[type="submit"],input[type="submit"],'
            +'button[name*="commit" i]');
          if(btn){btn.click();}
          else if(pw.form){pw.form.requestSubmit
            ?pw.form.requestSubmit():pw.form.submit();}
          else return JSON.stringify({state:"no_submit"});
          return JSON.stringify({state:"filled"});
        })()
        """
    }
}
