// Spectrum.exe: the Spectrum app window, with its own bundled Chromium engine (CEF via CefSharp).
// Nothing from Edge or WebView2 is used: the engine ships next to this exe, and Chromium's helper
// processes are this same exe (self-hosted), so every process in Task Manager is "Spectrum".
// Starts the backend (spectrum.ps1, next to this exe) hidden, then shows the UI.
//   Spectrum.exe --log   also shows the backend's scan / tracking log in a console.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using CefSharp;
using CefSharp.WinForms;

[assembly: AssemblyTitle("Spectrum")]
[assembly: AssemblyProduct("Spectrum game launcher")]
[assembly: AssemblyDescription("All-in-one game launcher with playtime tracking")]
[assembly: AssemblyVersion("1.2.0.0")]
[assembly: AssemblyFileVersion("1.2.0.0")]

static class Program
{
    internal static readonly string Dir = AppDomain.CurrentDomain.BaseDirectory;
    internal static readonly string DataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Spectrum");
    internal const string ShowEventName = "Spectrum.GameLauncher.Show";

    [STAThread]
    static int Main(string[] args)
    {
        // Chromium starts helper processes (renderer, GPU, ...) by re-running this exe with --type=...
        foreach (var a in args) if (a.StartsWith("--type=", StringComparison.Ordinal)) return CefSharp.BrowserSubprocess.SelfHost.Main(args);

        bool log = Array.Exists(args, a => a.Equals("--log", StringComparison.OrdinalIgnoreCase));

        // one window only: a second launch brings the existing one to the front
        bool first;
        var mutex = new Mutex(true, "Spectrum.GameLauncher.Window", out first);
        if (!first)
        {
            // the window may be hidden in the tray (no window handle to find): ask it to show itself
            try { EventWaitHandle ev; if (EventWaitHandle.TryOpenExisting(ShowEventName, out ev)) ev.Set(); } catch { }
            BringExistingToFront();
            return 0;
        }

        string script = Path.Combine(Dir, "spectrum.ps1");
        if (!File.Exists(script)) { Fail("spectrum.ps1 is missing from:\n" + Dir + "\n\nReinstall Spectrum to fix this."); return 1; }

        int port = FindBackend();
        if (port == 0) StartBackend(script, log);

        var settings = new CefSettings();
        settings.RootCachePath = Path.Combine(DataDir, "chromium");
        settings.CachePath = Path.Combine(DataDir, "chromium", "cache");
        settings.BrowserSubprocessPath = Application.ExecutablePath;
        settings.LocalesDirPath = Path.Combine(Dir, "locales");
        settings.ResourcesDirPath = Dir;
        settings.Locale = "en-US";
        settings.LogSeverity = LogSeverity.Disable;
        settings.BackgroundColor = 0xFF000000u | (uint)(Theme.Bg.R << 16 | Theme.Bg.G << 8 | Theme.Bg.B);
        settings.PersistSessionCookies = false;
        settings.CefCommandLineArgs.Add("disable-features", "Translate,MediaRouter,OptimizationHints,AutofillServerCommunication,SpareRendererForSitePerProcess");
        settings.CefCommandLineArgs.Add("disable-component-update");
        settings.CefCommandLineArgs.Add("disable-background-networking");
        settings.CefCommandLineArgs.Add("no-pings");
        settings.CefCommandLineArgs.Add("renderer-process-limit", "1");   // Spectrum only ever shows one page
        // diagnostics only: SPECTRUM_DEVTOOLS_PORT=9333 opens Chromium's DevTools protocol on localhost (never set by the app)
        int dbg; if (int.TryParse(Environment.GetEnvironmentVariable("SPECTRUM_DEVTOOLS_PORT"), out dbg) && dbg > 1024) settings.RemoteDebuggingPort = dbg;
        try
        {
            if (!Cef.Initialize(settings, true, (IBrowserProcessHandler)null)) { Fail("Spectrum's display engine failed to start."); return 1; }
        }
        catch (Exception e) { Fail("Spectrum's display engine failed to start:\n" + e.Message); return 1; }

        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        bool tray = Array.Exists(args, a => a.Equals("--tray", StringComparison.OrdinalIgnoreCase));
        Application.Run(new MainWindow(port, tray));
        Cef.Shutdown();
        GC.KeepAlive(mutex);
        return 0;
    }

    internal static void StartBackend(string script, bool log)
    {
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        var psi = new ProcessStartInfo(ps)
        {
            Arguments = "-NoProfile -STA -ExecutionPolicy Bypass " + (log ? "-NoExit " : "-WindowStyle Hidden ") + "-File \"" + script + "\" -Hosted",
            WorkingDirectory = Dir,
            UseShellExecute = log,
            CreateNoWindow = !log,
            WindowStyle = log ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden,
        };
        try { Process.Start(psi); } catch (Exception e) { Fail("Could not start Spectrum:\n" + e.Message); }
    }

    // the backend listens on 47821, or the next free port
    // All ten ports are probed at once: a port nobody listens on costs the full timeout, so probing them one
    // after another took ~4 s per pass (before the backend was even started, and again while waiting for it).
    internal static int FindBackend()
    {
        var probes = new Task<bool>[10];
        for (int i = 0; i < probes.Length; i++) { int p = 47821 + i; probes[i] = Task.Run(() => Ping(p)); }
        try { Task.WaitAll(probes); } catch { }
        for (int i = 0; i < probes.Length; i++) if (probes[i].Status == TaskStatus.RanToCompletion && probes[i].Result) return 47821 + i;
        return 0;
    }

    static bool Ping(int p)
    {
        try
        {
            var rq = (HttpWebRequest)WebRequest.Create("http://localhost:" + p + "/api/ping");
            rq.Timeout = 400; rq.Proxy = null;
            using (var rs = rq.GetResponse())
            using (var sr = new StreamReader(rs.GetResponseStream()))
                return sr.ReadToEnd().Trim() == "spectrum";
        }
        catch { return false; }
    }

    static void BringExistingToFront()
    {
        var me = Process.GetCurrentProcess();
        foreach (var p in Process.GetProcessesByName(me.ProcessName))
        {
            if (p.Id == me.Id || p.MainWindowHandle == IntPtr.Zero) continue;
            if (Native.IsIconic(p.MainWindowHandle)) Native.ShowWindow(p.MainWindowHandle, 9);
            Native.SetForegroundWindow(p.MainWindowHandle);
            return;
        }
    }

    internal static void Fail(string msg) { MessageBox.Show(msg, "Spectrum", MessageBoxButtons.OK, MessageBoxIcon.Error); }

    internal static void OpenExternal(string uri)
    {
        if (uri != null && (uri.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || uri.StartsWith("https://", StringComparison.OrdinalIgnoreCase)))
            try { Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true }); } catch { }
    }
}

// last theme the page reported (bg colour + light/dark), so the window opens in the right colours
static class Theme
{
    static readonly string File_ = Path.Combine(Program.DataDir, "theme.txt");
    internal static Color Bg = Color.FromArgb(6, 7, 11);
    internal static bool Light;
    static Theme()
    {
        try { var v = File.ReadAllText(File_).Split(','); Bg = Color.FromArgb(int.Parse(v[0]), int.Parse(v[1]), int.Parse(v[2])); Light = v.Length > 3 && v[3] == "1"; } catch { }
    }
    internal static void Save() { try { File.WriteAllText(File_, Bg.R + "," + Bg.G + "," + Bg.B + "," + (Light ? "1" : "0")); } catch { } }
}

static class Native
{
    [DllImport("user32.dll")] internal static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] internal static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] internal static extern bool IsIconic(IntPtr h);
    [DllImport("dwmapi.dll")] internal static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);
}

// links to other sites open in the default browser, never inside the app
class Popups : CefSharp.Handler.LifeSpanHandler
{
    protected override bool OnBeforePopup(IWebBrowser chromiumWebBrowser, IBrowser browser, IFrame frame, string targetUrl, string targetFrameName,
        WindowOpenDisposition targetDisposition, bool userGesture, IPopupFeatures popupFeatures, IWindowInfo windowInfo, IBrowserSettings browserSettings,
        ref bool noJavascriptAccess, out IWebBrowser newBrowser)
    {
        newBrowser = null;
        Program.OpenExternal(targetUrl);
        return true;
    }
}
class Navigation : CefSharp.Handler.RequestHandler
{
    readonly Func<string> home;
    public Navigation(Func<string> home) { this.home = home; }
    protected override bool OnBeforeBrowse(IWebBrowser chromiumWebBrowser, IBrowser browser, IFrame frame, IRequest request, bool userGesture, bool isRedirect)
    {
        string h = home();
        if (!frame.IsMain || h == null || request.Url.StartsWith(h, StringComparison.OrdinalIgnoreCase) || request.Url == "about:blank") return false;
        Program.OpenExternal(request.Url);
        return true;
    }
}
// the app draws its own right-click menu; no browser menu (Back / Reload / Inspect)
class NoMenu : CefSharp.Handler.ContextMenuHandler
{
    protected override void OnBeforeContextMenu(IWebBrowser chromiumWebBrowser, IBrowser browser, IFrame frame, IContextMenuParams parameters, IMenuModel model) { model.Clear(); }
}

class MainWindow : Form
{
    readonly ChromiumWebBrowser web;
    readonly Label status = new Label();
    readonly string boundsFile = Path.Combine(Program.DataDir, "window.txt");
    int port;
    readonly NotifyIcon tray = new NotifyIcon();
    bool quitting, startHidden;

    public MainWindow(int port, bool startHidden = false)
    {
        this.port = port;
        this.startHidden = startHidden;
        if (startHidden) { Opacity = 0; ShowInTaskbar = false; }
        SetupTray();
        Text = "Spectrum";
        BackColor = Theme.Bg;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        StartPosition = FormStartPosition.CenterScreen;
        MinimumSize = new Size(980, 640);
        Size = new Size(1480, 920);
        LoadBounds();

        status.Text = "Starting Spectrum…";
        status.ForeColor = Theme.Light ? Color.FromArgb(95, 100, 118) : Color.FromArgb(140, 146, 170);
        status.Font = new Font("Segoe UI", 11f);
        status.TextAlign = ContentAlignment.MiddleCenter;
        status.Dock = DockStyle.Fill;

        web = new ChromiumWebBrowser("about:blank") { Dock = DockStyle.Fill };
        web.LifeSpanHandler = new Popups();
        web.RequestHandler = new Navigation(() => this.port > 0 ? "http://localhost:" + this.port + "/" : null);
        web.MenuHandler = new NoMenu();
        // the page reports theme changes (CefSharp.PostMessage) so the title bar can match
        web.JavascriptMessageReceived += (o, a) =>
        {
            var d = a.Message as System.Collections.Generic.IDictionary<string, object>;
            object type, bg, light;
            if (d == null || !d.TryGetValue("type", out type) || (string)type != "theme" || !d.TryGetValue("bg", out bg)) return;
            try
            {
                var v = ((string)bg).Split(',');
                Theme.Bg = Color.FromArgb(int.Parse(v[0].Trim()), int.Parse(v[1].Trim()), int.Parse(v[2].Trim()));
                Theme.Light = d.TryGetValue("light", out light) && light is bool && (bool)light;
                Theme.Save();
                BeginInvoke((Action)(() => { BackColor = Theme.Bg; ApplyTitleBar(); }));
            }
            catch { }
        };
        web.FrameLoadEnd += (o, a) =>
        {
            if (a.Frame.IsMain && a.Url.StartsWith("http://localhost:")) BeginInvoke((Action)(() => { status.Visible = false; web.BringToFront(); }));
        };
        Controls.Add(web);
        Controls.Add(status);
        status.BringToFront();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        ApplyTitleBar();
    }

    // title bar matches the theme: dark/light mode + caption tinted to the app background (COLORREF is BGR)
    void ApplyTitleBar()
    {
        int dark = Theme.Light ? 0 : 1, caption = Theme.Bg.B << 16 | Theme.Bg.G << 8 | Theme.Bg.R, text = Theme.Light ? 0x00281E1A : 0x00F6EEEC;
        Native.DwmSetWindowAttribute(Handle, 20, ref dark, 4);
        Native.DwmSetWindowAttribute(Handle, 35, ref caption, 4);
        Native.DwmSetWindowAttribute(Handle, 36, ref text, 4);
    }

    protected override async void OnShown(EventArgs e)
    {
        base.OnShown(e);
        // started with Windows (--tray): stay in the tray; the page still loads so it is instant when opened
        if (startHidden) { Hide(); Opacity = 1; ShowInTaskbar = true; }
        // wait for the backend (first start can take a few seconds while it loads the library)
        var sw = Stopwatch.StartNew();
        while (port == 0 && sw.Elapsed.TotalSeconds < 45)
        {
            await Task.Delay(300);
            port = await Task.Run(() => Program.FindBackend());
        }
        if (port == 0) { status.Text = "Spectrum's background service didn't start.\nTry \"Spectrum (with log)\" from the Start menu to see why."; return; }
        // When the background service is already running (it keeps tracking a game after the window closes), the port
        // is known straight away and Load() used to run before Chromium had created the browser, so it was dropped and
        // the window sat on "Starting Spectrum…" for good. Wait for the browser first, then retry if the page never arrives.
        string url = "http://localhost:" + port + "/";
        var init = Stopwatch.StartNew();
        while (!web.IsBrowserInitialized && init.Elapsed.TotalSeconds < 15) await Task.Delay(30);
        web.Load(url);
        for (int retry = 0; retry < 3 && status.Visible; retry++)
        {
            await Task.Delay(5000);
            if (status.Visible) web.Load(url);
        }
    }

    // minimised: tell Chromium the page is hidden so it stops animating (saves CPU/GPU while gaming)
    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        if (web == null || !web.IsBrowserInitialized) return;
        var host = web.GetBrowserHost();
        if (host != null) host.WasHidden(WindowState == FormWindowState.Minimized);
    }

    void LoadBounds()
    {
        try
        {
            var v = File.ReadAllText(boundsFile).Split(',');
            var r = new Rectangle(int.Parse(v[0]), int.Parse(v[1]), int.Parse(v[2]), int.Parse(v[3]));
            foreach (var sc in Screen.AllScreens)
                if (sc.WorkingArea.IntersectsWith(r)) { StartPosition = FormStartPosition.Manual; Bounds = r; break; }
            if (v.Length > 4 && v[4] == "max") WindowState = FormWindowState.Maximized;
        }
        catch { }
    }

    // closing the window hides Spectrum in the tray (it keeps tracking playtime); "Quit Spectrum" in the tray menu closes it
    void SetupTray()
    {
        tray.Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        tray.Text = "Spectrum";
        var menu = new ContextMenuStrip();
        menu.Items.Add("Open Spectrum", null, (o, a) => ShowFromTray()).Font = new Font(menu.Font, FontStyle.Bold);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Quit Spectrum", null, (o, a) => { quitting = true; Close(); });
        tray.ContextMenuStrip = menu;
        tray.MouseClick += (o, a) => { if (a.Button == MouseButtons.Left) ShowFromTray(); };
        tray.Visible = true;
        // a second launch of Spectrum.exe signals this event instead of opening another window
        var ev = new EventWaitHandle(false, EventResetMode.AutoReset, Program.ShowEventName);
        var th = new Thread(() => { while (true) { ev.WaitOne(); try { BeginInvoke((Action)ShowFromTray); } catch { return; } } }) { IsBackground = true };
        th.Start();
    }

    // Settings > App > "Close button hides to the tray" (on unless turned off)
    static bool CloseToTray()
    {
        try { return !System.Text.RegularExpressions.Regex.IsMatch(File.ReadAllText(Path.Combine(Program.DataDir, "settings.json")), "\"closeToTray\"\\s*:\\s*false"); }
        catch { return true; }
    }

    void ShowFromTray()
    {
        if (!Visible) Show();
        if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
        SetHidden(false);
        Activate(); Native.SetForegroundWindow(Handle);
    }

    void SetHidden(bool hidden)
    {
        if (web == null || !web.IsBrowserInitialized) return;
        var host = web.GetBrowserHost();
        if (host != null) host.WasHidden(hidden);
        // in the tray Spectrum only waits: let games have the CPU first
        try { Process.GetCurrentProcess().PriorityClass = hidden ? ProcessPriorityClass.BelowNormal : ProcessPriorityClass.Normal; } catch { }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!quitting && e.CloseReason == CloseReason.UserClosing && CloseToTray())
        {
            e.Cancel = true;
            SaveBounds();
            Hide(); SetHidden(true);
            string hint = Path.Combine(Program.DataDir, "tray-hint.txt");
            if (!File.Exists(hint))
            {
                try { File.WriteAllText(hint, "shown"); } catch { }
                tray.ShowBalloonTip(4000, "Spectrum is still running", "It keeps tracking your playtime here. Right-click the icon and choose Quit Spectrum to close it.", ToolTipIcon.Info);
            }
            return;
        }
        tray.Visible = false;
        SaveBounds();
        base.OnFormClosing(e);
    }

    void SaveBounds()
    {
        try
        {
            Directory.CreateDirectory(Program.DataDir);
            var b = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
            File.WriteAllText(boundsFile, b.X + "," + b.Y + "," + b.Width + "," + b.Height + (WindowState == FormWindowState.Maximized ? ",max" : ""));
        }
        catch { }
    }
}
