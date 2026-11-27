using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace App.Stato;

/// <summary>
/// Uno stato che avvisa quando cambia, come <c>@Observable</c> in Swift: le viste lo ascoltano e si ridisegnano.
/// </summary>
public abstract class Osservabile : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected bool Imposta<T>(ref T campo, T valore, [CallerMemberName] string nome = "")
    {
        if (EqualityComparer<T>.Default.Equals(campo, valore)) return false;
        campo = valore;
        Avvisa(nome);
        return true;
    }

    protected void Avvisa([CallerMemberName] string nome = "") => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nome));
}

/// <summary>
/// Il lavoro in corso (letture dalla rete, immagini da decodificare). Serve agli scatti: si fotografa quando non c'è
/// più niente in arrivo, invece di aspettare a caso.
/// </summary>
public static class Lavori
{
    static int inCorso;

    public static int InCorso => Volatile.Read(ref inCorso);

    /// <summary>Segue un compito finché finisce, comunque finisca.</summary>
    public static async Task<T> Segui<T>(Task<T> compito)
    {
        Interlocked.Increment(ref inCorso);
        try { return await compito; }
        finally { Interlocked.Decrement(ref inCorso); }
    }

    public static async Task Segui(Task compito)
    {
        Interlocked.Increment(ref inCorso);
        try { await compito; }
        finally { Interlocked.Decrement(ref inCorso); }
    }

    /// <summary>Fa partire un compito senza aspettarlo, ma tenendolo fra quelli in corso. Gli errori non escono.</summary>
    public static void Avvia(Func<Task> compito) => _ = Segui(Protetto(compito));

    static async Task Protetto(Func<Task> compito)
    {
        try { await compito(); }
        catch (OperationCanceledException) { }
        catch (Exception e) { System.Diagnostics.Debug.WriteLine(e); }
    }
}
