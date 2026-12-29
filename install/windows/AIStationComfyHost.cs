using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

// Small native Windows client for the already-running AI Station ComfyUI
// service. It deliberately uses Edge app mode as a dependency-free fallback:
// the window has no normal browser chrome and gets a private AI Station profile.
internal static class AIStationComfyHost
{
    [STAThread]
    private static int Main(string[] args)
    {
        string browser = FindBrowser();
        if (args.Length == 1 && args[0] == "--check") return browser == null ? 1 : 0;
        try
        {
            string root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, @"..\.."));
            string url = "http://127.0.0.1:8188/";
            foreach (string arg in args)
            {
                if (arg.StartsWith("--install-root=", StringComparison.OrdinalIgnoreCase))
                    root = Path.GetFullPath(arg.Substring("--install-root=".Length));
                else if (arg.StartsWith("--url=", StringComparison.OrdinalIgnoreCase))
                    url = arg.Substring("--url=".Length);
            }
            if (!IsLoopbackHttp(url)) return 2;
            if (browser == null)
            {
                MessageBox.Show("Microsoft Edge or Google Chrome is required for the AI Station ComfyUI window.", "AI Station", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
            string profile = Path.Combine(root, "state", "windows", "comfyui", Path.GetFileNameWithoutExtension(browser) + "-profile");
            Directory.CreateDirectory(profile);
            var start = new ProcessStartInfo
            {
                FileName = browser,
                Arguments = "--app=" + Quote(url) + " --user-data-dir=" + Quote(profile) +
                    " --no-first-run --no-default-browser-check --disable-features=msEdgeSidebarV2",
                WorkingDirectory = Path.GetDirectoryName(browser),
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using (Process.Start(start)) { }
            return 0;
        }
        catch (Exception error)
        {
            MessageBox.Show(error.Message, "AI Station", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static bool IsLoopbackHttp(string value)
    {
        Uri uri;
        return Uri.TryCreate(value, UriKind.Absolute, out uri) && string.IsNullOrEmpty(uri.UserInfo) &&
            uri.Scheme == Uri.UriSchemeHttp &&
            (uri.Host == "127.0.0.1" || uri.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase));
    }

    private static string FindBrowser()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        string programFilesX86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        string[] candidates = {
            Path.Combine(local, "Microsoft", "Edge", "Application", "msedge.exe"),
            Path.Combine(programFiles, "Microsoft", "Edge", "Application", "msedge.exe"),
            Path.Combine(programFilesX86, "Microsoft", "Edge", "Application", "msedge.exe"),
            Path.Combine(local, "Google", "Chrome", "Application", "chrome.exe"),
            Path.Combine(programFiles, "Google", "Chrome", "Application", "chrome.exe"),
            Path.Combine(programFilesX86, "Google", "Chrome", "Application", "chrome.exe")
        };
        foreach (string candidate in candidates)
            if (File.Exists(candidate)) return candidate;
        return null;
    }

    private static string Quote(string value)
    {
        return "\"" + value.TrimEnd('\\').Replace("\"", "\\\"") + "\"";
    }
}
