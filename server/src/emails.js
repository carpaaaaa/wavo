// Le email coi codici: verifica dell'indirizzo e password nuova. Oggetto che comincia col codice (si legge già
// dalla notifica), un testo semplice e un HTML minimo: caratteri di sistema, il codice grande, una riga che spiega.
// Nessun colore di fondo e nessun colore del testo: così ogni programma di posta la mostra bene in chiaro e in scuro.

const esc = (s) => String(s).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);

const TEXTS = {
  en: {
    subject: (code, name) => `${code} is your ${name} code`,
    verify: (name) => `Use this code to confirm your email address on ${name}.`,
    reset: (name) => `Use this code to choose a new ${name} password.`,
    valid: 'It is valid for 15 minutes.',
    ignore: {
      verify: 'If you did not ask for it, ignore this email.',
      reset: 'If you did not ask for it, ignore this email: your password stays the same.',
    },
  },
  it: {
    subject: (code, name) => `${code} è il tuo codice per ${name}`,
    verify: (name) => `Usa questo codice per confermare il tuo indirizzo email su ${name}.`,
    reset: (name) => `Usa questo codice per scegliere una nuova password di ${name}.`,
    valid: 'Vale 15 minuti.',
    ignore: {
      verify: 'Se non l’hai chiesto tu, ignora questa email.',
      reset: 'Se non l’hai chiesto tu, ignora questa email: la password resta quella di prima.',
    },
  },
};

const FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif";

function html(lang, name, subject, line, code, footer) {
  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>${esc(subject)}</title>
</head>
<body style="margin:0;padding:0;font-family:${FONT};">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">
<tr><td align="center" style="padding:40px 24px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:420px;">
<tr><td style="font-family:${FONT};font-size:15px;font-weight:600;letter-spacing:0.01em;padding-bottom:28px;">${esc(name)}</td></tr>
<tr><td style="font-family:${FONT};font-size:16px;line-height:24px;padding-bottom:20px;">${esc(line)}</td></tr>
<tr><td style="font-family:${FONT};font-size:40px;line-height:48px;font-weight:700;letter-spacing:0.18em;padding:18px 0;border-top:1px solid rgba(128,128,128,0.35);border-bottom:1px solid rgba(128,128,128,0.35);">${esc(code)}</td></tr>
<tr><td style="font-family:${FONT};font-size:13px;line-height:20px;padding-top:20px;opacity:0.7;">${esc(footer)}</td></tr>
</table>
</td></tr>
</table>
</body>
</html>`;
}

/**
 * L'email con un codice. `purpose`: 'verify' (conferma dell'indirizzo) o 'reset' (password nuova).
 * `lang`: 'it' o 'en' (di base). `name`: il nome del prodotto, da src/brand.js.
 */
export function codeEmail(purpose, code, lang, name) {
  const language = lang === 'it' ? 'it' : 'en';
  const t = TEXTS[language];
  const subject = t.subject(code, name);
  const line = t[purpose](name);
  const footer = `${t.valid} ${t.ignore[purpose]}`;
  return {
    subject,
    text: `${line}\n\n${code}\n\n${footer}`,
    html: html(language, name, subject, line, code, footer),
  };
}
