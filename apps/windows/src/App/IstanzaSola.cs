using System.IO.Pipes;

namespace App;

/// <summary>
/// Una copia sola dell'app per persona: due copie vorrebbero dire due lettori, due voci nei controlli multimediali e
/// due che scrivono cronologia e impostazioni. La prima tiene un mutex con nome; la seconda lo trova preso, chiama la
/// prima su un tubo con nome (che porta la sua finestra davanti) ed esce. Le prove senza finestre non passano di qui:
/// lo usa solo <see cref="Program.Main"/>.
/// </summary>
public sealed class IstanzaSola : IDisposable
{
    readonly Mutex mutex;
    readonly string tubo;
    readonly CancellationTokenSource fine = new();
    readonly Lock gate = new();
    Action? chiamata;
    bool chiamataInAttesa;

    IstanzaSola(Mutex mutex, string tubo)
    {
        this.mutex = mutex;
        this.tubo = tubo;
        _ = Ascolta();
    }

    /// <summary>
    /// Prende il posto della copia unica. Null se un'altra copia c'è già: in quel caso le si è già chiesto di venire
    /// davanti, e chi chiama esce.
    /// </summary>
    /// <param name="identificativo">Il nome che distingue l'app (<c>Marchio.Identificativo</c>; le prove ne usano uno a caso).</param>
    public static IstanzaSola? Prendi(string identificativo)
    {
        // per persona: un altro utente sullo stesso computer ha la sua copia
        var nome = $"{identificativo}.{Environment.UserName}";
        var mutex = new Mutex(initiallyOwned: false, @"Local\" + nome);
        bool mio;
        try { mio = mutex.WaitOne(0); }
        catch (AbandonedMutexException) { mio = true; } // la copia di prima si è chiusa male: il posto è libero
        if (mio) return new IstanzaSola(mutex, nome);
        mutex.Dispose();
        Chiama(nome);
        return null;
    }

    /// <summary>Chi porta la finestra davanti quando un'altra copia prova a partire. Una chiamata arrivata prima aspetta qui.</summary>
    public void QuandoChiamata(Action davanti)
    {
        bool subito;
        lock (gate)
        {
            chiamata = davanti;
            subito = chiamataInAttesa;
            chiamataInAttesa = false;
        }
        if (subito) davanti();
    }

    static void Chiama(string nome)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", nome, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            client.Connect(2000);
            // su Windows chi è davanti è questa copia appena aperta: le si dà il permesso di passare il posto alla prima,
            // se no la sua finestra lampeggerebbe soltanto nella barra
            if (OperatingSystem.IsWindows()) AllowSetForegroundWindow(QualunqueProcesso);
            client.WriteByte(1);
            client.Flush();
        }
        catch (Exception)
        {
            // la prima copia sta ancora partendo o chiudendo: si esce lo stesso, senza una seconda copia
        }
    }

    const int QualunqueProcesso = -1; // ASFW_ANY

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    static extern bool AllowSetForegroundWindow(int processo);

    async Task Ascolta()
    {
        while (!fine.IsCancellationRequested)
        {
            try
            {
                await using var server = new NamedPipeServerStream(tubo, PipeDirection.In, 1, PipeTransmissionMode.Byte,
                                                                   PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await server.WaitForConnectionAsync(fine.Token).ConfigureAwait(false);
                var letto = new byte[1];
                if (await server.ReadAsync(letto, fine.Token).ConfigureAwait(false) != 1) continue;
                Action? davanti;
                lock (gate)
                {
                    davanti = chiamata;
                    if (davanti is null) chiamataInAttesa = true;
                }
                davanti?.Invoke();
            }
            catch (OperationCanceledException) { return; }
            catch (Exception)
            {
                // un tubo andato male non ferma l'app: si riprova fra poco
                try { await Task.Delay(500, fine.Token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
            }
        }
    }

    /// <summary>Lascia il posto. Va chiamato dal filo che l'ha preso (quello di <see cref="Program.Main"/>).</summary>
    public void Dispose()
    {
        fine.Cancel();
        try { mutex.ReleaseMutex(); } catch (ApplicationException) { }
        mutex.Dispose();
    }
}
