using AdaManagement.Server.Api;
using AdaManagement.Server.Auth;
using AdaManagement.Server.Data;
using AdaManagement.Server.Domain;
using AdaManagement.Server.Tournaments.Application;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.EntityFrameworkCore;

// Hideg indulás mérése: a naplóban „[indulás]” sorok mutatják, mennyi idő telt el a folyamat indulása óta az egyes
// lépésekig (futtatókörnyezet betöltése, szolgáltatások, figyelés, első kérés, adatbázis).
var processStart = System.Diagnostics.Process.GetCurrentProcess().StartTime;
void Mark(string step) => Console.WriteLine($"[indulás] {step}: {(DateTime.Now - processStart).TotalSeconds:0.0} mp");
Mark("Program eleje");

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddDbContext<AppDbContext>(o => o.UseSqlServer(
    builder.Configuration.GetConnectionString("Default"),
    // Az Azure SQL free offer serverless: szünetelés után ébredni kell neki, addig újrapróbálunk.
    sql => sql.EnableRetryOnFailure(maxRetryCount: 8, maxRetryDelay: TimeSpan.FromSeconds(10), errorNumbersToAdd: null)));

builder.Services.AddDataProtection()
    .PersistKeysToDbContext<AppDbContext>()
    .SetApplicationName("AdaManagement");

builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton<AppClock>();
builder.Services.AddOwnerAuth(builder.Configuration, builder.Environment);
builder.Services.AddProblemDetails();
builder.Services.AddTournaments();

builder.Services.Configure<ForwardedHeadersOptions>(o =>
{
    // Az App Service front-endje mögött a https sémát a fejlécből kell visszaállítani (Google redirect_uri miatt).
    o.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    o.KnownIPNetworks.Clear();
    o.KnownProxies.Clear();
});

var app = builder.Build();
Mark("Szolgáltatások kész (Build)");

// Hideg indulás: az alvó Azure SQL ébredése (és az EF-modell felépítése) induljon el már most, a szerver indulásával
// párhuzamosan, ne csak az első kéréskor. Nem időzített ping: csak akkor fut, amikor a szerver amúgy is felébred.
app.Lifetime.ApplicationStarted.Register(() => _ = Task.Run(async () =>
{
    Mark("A szerver figyel");
    try
    {
        using var scope = app.Services.CreateScope();
        await scope.ServiceProvider.GetRequiredService<AppDbContext>().Settings.AnyAsync();
        Mark("Adatbázis kész");
    }
    catch (Exception ex)
    {
        app.Logger.LogInformation(ex, "Az adatbázis előzetes ébresztése nem sikerült; az első kérés újrapróbálja.");
    }
}));

var firstRequestDone = 0;
app.Use(async (ctx, next) =>
{
    await next(ctx);
    if (Interlocked.Exchange(ref firstRequestDone, 1) == 0) Mark($"Első kérés kiszolgálva ({ctx.Request.Path})");
});

app.UseForwardedHeaders();

// Biztonsági fejlécek minden válaszra: idegen oldal nem ágyazhatja be (clickjacking), nincs MIME-találgatás.
app.Use((ctx, next) =>
{
    ctx.Response.OnStarting(() =>
    {
        var h = ctx.Response.Headers;
        h["Content-Security-Policy"] = "frame-ancestors 'none'";
        h["X-Frame-Options"] = "DENY";
        h["X-Content-Type-Options"] = "nosniff";
        h["Referrer-Policy"] = "same-origin";
        return Task.CompletedTask;
    });
    return next(ctx);
});
if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler();
    app.UseHsts();
    app.UseHttpsRedirection();
}
else
{
    app.UseWebAssemblyDebugging();
}

app.UseAuthentication();
app.UseAuthorization();
app.UseApiCsrfHeader();

app.MapAccountEndpoints(app.Configuration);
app.MapApi();
// A kliens összes statikus fájlja (a _framework és az ujjlenyomatos pl. js/ambient.<hash>.js is) – a UseStaticFiles ezeket nem ismeri.
app.MapStaticAssets();
app.MapFallbackToFile("index.html");
Mark("Útvonalak kész (indul a webszerver)");

app.Run();

public partial class Program;
