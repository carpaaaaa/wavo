// Le jam vere fra due app, su un server di prova (mai quello vero): una ospita, l'altra entra. Le piastre suonano a
// -100 dB. Le due app si passano il codice della stanza in un file.
//
//   Diag --app --server <url> --sessione <token> --jam ospita <file-codice> [--secondi 60]
//   Diag --app --server <url> --sessione <token> --jam entra <file-codice> [--secondi 40]
using App.Stato;
using PlayerModels;

namespace Diag;

static class Jam
{
    public static async Task Prova(AppModel modello, int secondi)
    {
        var args = Environment.GetCommandLineArgs();
        var posto = Array.IndexOf(args, "--jam");
        var ruolo = args[posto + 1];
        var file = args[posto + 2];
        var l = modello.Lettore;
        var jam = modello.Servizi.Jam;
        // aspetta che il server abbia detto chi sono
        for (var i = 0; i < 100 && modello.Servizi.Account.Account is null; i++) await Task.Delay(100);
        Program.Say($"{ruolo}: account {modello.Servizi.Account.Account?.Handle ?? "NESSUNO"}, servizio jam {jam.GetType().Name}");
        var notificheCoda = 0;
        l.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(Lettore.Coda)) notificheCoda++; };
        string? rifiuto = null;
        if (jam is System.ComponentModel.INotifyPropertyChanged osservabile)
            osservabile.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(IServizioJam.Rifiuto) && jam.Rifiuto is { } r) { rifiuto = r; Program.Say($"  RIFIUTO della stanza: {r}"); } };

        if (ruolo == "ospita")
        {
            var puo = await jam.PuoAnnunciare();
            Program.Say($"può fare stanze pubbliche: {puo}");
            await jam.Apri(new AnnuncioStanza("Prova da Windows", "Una riga di prova", Pubblica: true));
            Program.Say($"stanza aperta: {jam.Stato?.Codice} titolo='{jam.Stato?.Annuncio.Titolo}' riga='{jam.Stato?.Annuncio.Riga}' pubblica={jam.Stato?.Annuncio.Pubblica}");
            await File.WriteAllTextAsync(file, jam.Stato?.Codice ?? "");
            var brani = (await modello.Servizi.Catalogo.Cerca("Blinding Lights The Weeknd")).Brani.Take(2).ToList();
            await jam.Aggiungi(brani);
            await Task.Delay(800);
            l.Alterna();
            Program.Say($"messi in coda {brani.Count} brani e premuto play");
        }
        else
        {
            string codice = "";
            for (var i = 0; i < 300 && (codice = File.Exists(file) ? (await File.ReadAllTextAsync(file)).Trim() : "").Length != 6; i++) await Task.Delay(200);
            Program.Say($"codice letto: {codice}");
            // prima di entrare: chi non ha badge non può fare una stanza pubblica
            try
            {
                await jam.Apri(new AnnuncioStanza("Non dovrei", "", Pubblica: true));
                Program.Say("SBAGLIATO: stanza pubblica aperta senza badge");
                await jam.Esci();
            }
            catch (Exception e) { Program.Say($"senza badge, stanza pubblica rifiutata: {e.Message}"); }
            var pubbliche = await jam.StanzePubbliche();
            Program.Say($"stanze pubbliche viste: {string.Join(", ", pubbliche.Select(p => $"{p.Codice} '{p.Titolo}' di @{p.Ospite.Handle}, {p.Ascoltano} dentro"))}");
            await jam.Entra(codice);
            Program.Say($"entrato: titolo='{jam.Stato?.Annuncio.Titolo}' persone={jam.Stato?.Persone.Count} coda={jam.Stato?.Coda.Count}");
        }

        notificheCoda = 0;
        for (var s = 1; s <= secondi; s++)
        {
            await Task.Delay(1000);
            if (ruolo == "entra" && s == 8) { Program.Say("  l'ospite prova «avanti» (non può comandare)"); l.Avanti(); }
            if (ruolo == "ospita" && s == 12 && l.Durata > 20) { Program.Say($"  l'ospite salta a {l.Durata - 12:0} s, vicino alla fine dell'ultimo brano"); l.Cerca(l.Durata - 12); }
            if (s % 3 == 0)
            {
                var st = jam.Stato;
                Program.Say($"t+{s,3}: brano='{l.Corrente?.Title}' pos={l.PosizioneOra():0.0} suonando={l.Suonando} carica={l.InCaricamento} | persone={st?.Persone.Count} coda={st?.Coda.Count} automatici={st?.Coda.Count(v => v.Automatico)} | avvisi coda in 3 s: {notificheCoda}");
                notificheCoda = 0;
            }
        }
        await jam.Esci();
        Program.Say($"{ruolo}: uscito. Ultimo rifiuto visto: {rifiuto ?? "nessuno"}");
    }
}
