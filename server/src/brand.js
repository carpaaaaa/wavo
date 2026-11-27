// Il nome del prodotto sta solo qui. Le email e ogni testo che arriva alle persone lo leggono da `appName`:
// se il nome cambia, si cambia questa riga (o la variabile APP_NAME in wrangler.jsonc) e nient'altro.

const NAME = 'Solco';

/** Il nome da mostrare: la variabile APP_NAME se c'è, altrimenti quello di base. */
export const appName = (env) => String(env?.APP_NAME ?? '').trim() || NAME;

/**
 * Lo schema degli indirizzi che aprono l'app sul computer (per esempio dopo l'accesso dal browser): la variabile
 * APP_SCHEME se c'è, altrimenti il nome di base in minuscolo.
 */
export const appScheme = (env) => String(env?.APP_SCHEME ?? '').trim().toLowerCase().replace(/[^a-z0-9+.-]/g, '') || NAME.toLowerCase().replace(/[^a-z0-9]/g, '');

export default NAME;
