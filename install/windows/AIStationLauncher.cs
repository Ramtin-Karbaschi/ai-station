using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

internal static class AIStationLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length == 1 && string.Equals(args[0], "--berd-credential", StringComparison.Ordinal))
            return RunBerdCredentialHelper();
        if (args.Length == 2 && string.Equals(args[0], "--task", StringComparison.Ordinal))
            return RunTask(args[1]);

        try
        {
            string directory = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(directory, "AIStationControlCenter.ps1");
            var arguments = new StringBuilder("-NoProfile -STA -ExecutionPolicy RemoteSigned -File ");
            arguments.Append(Quote(script));
            foreach (string argument in args)
            {
                arguments.Append(' ').Append(Quote(argument));
            }

            var start = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = arguments.ToString(),
                WorkingDirectory = directory,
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

    private static int RunTask(string payload)
    {
        try
        {
            string[] parts = payload.Split('.');
            if (parts.Length != 3) return 2;
            for (int index = 0; index < parts.Length; index++)
                parts[index] = Encoding.UTF8.GetString(Convert.FromBase64String(parts[index]));
            string directory = AppDomain.CurrentDomain.BaseDirectory;
            string root = Path.GetFullPath(Path.Combine(directory, @"..\.."));
            string exe = Path.GetFullPath(parts[0]);
            string windowsPowerShell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            string powerShell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"PowerShell\7\pwsh.exe");
            string runtime = Path.Combine(root, "runtime", "python") + Path.DirectorySeparatorChar;
            bool allowedPython = exe.StartsWith(runtime, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(Path.GetFileName(exe), "python.exe", StringComparison.OrdinalIgnoreCase);
            if (!allowedPython && !string.Equals(exe, windowsPowerShell, StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(exe, powerShell, StringComparison.OrdinalIgnoreCase))
                return 2;
            var start = new ProcessStartInfo
            {
                FileName = exe,
                Arguments = parts[1],
                WorkingDirectory = string.IsNullOrEmpty(parts[2]) ? directory : parts[2],
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using (var job = AIStation.StationProcessJob.Create())
            using (Process process = Process.Start(start))
            {
                try { AIStation.StationProcessJob.Attach(job, process.Handle); }
                catch { if (!process.HasExited) process.Kill(); throw; }
                Task stdout = process.StandardOutput.BaseStream.CopyToAsync(Stream.Null);
                Task stderr = process.StandardError.BaseStream.CopyToAsync(Stream.Null);
                process.WaitForExit();
                Task.WaitAll(new[] { stdout, stderr }, 2000);
                return process.ExitCode;
            }
        }
        catch
        {
            return 1;
        }
    }

    private static int RunBerdCredentialHelper()
    {
        try
        {
            string helper = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "native", "Read-BerdGatewayKey.ps1");
            if (!File.Exists(helper)) return 1;

            var start = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File " + Quote(helper),
                WorkingDirectory = Path.GetDirectoryName(helper),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using (Process process = Process.Start(start))
            {
                // The helper's stdout is the only permitted output: Goose captures
                // it as the credential. Never surface errors or show a dialog here.
                Task stderr = process.StandardError.BaseStream.CopyToAsync(Stream.Null);
                using (Stream output = Console.OpenStandardOutput())
                    process.StandardOutput.BaseStream.CopyTo(output);
                process.WaitForExit();
                stderr.Wait(5000);
                return process.ExitCode == 0 ? 0 : 1;
            }
        }
        catch
        {
            return 1;
        }
    }

    private static string Quote(string value)
    {
        var result = new StringBuilder("\"");
        int slashes = 0;
        foreach (char character in value)
        {
            if (character == '\\')
            {
                slashes++;
                continue;
            }
            if (character == '"') result.Append('\\', slashes + 1);
            result.Append('\\', slashes).Append(character);
            slashes = 0;
        }
        return result.Append('\\', slashes * 2).Append('"').ToString();
    }
}
