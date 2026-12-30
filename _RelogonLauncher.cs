// ============================================================================
//  _RelogonLauncher.cs
//
//  The visible entry point of the "Relogon" feature and the worker that the
//  scheduled task runs with the highest privileges.
//
//    Relogon.exe              trigger the scheduled task (no UAC, no window)
//    Relogon.exe /run         same
//    Relogon.exe /verbose     run the engine with a visible window (asks UAC);
//                            use it to enter / update the stored password
//    Relogon.exe /task        worker - started by the task, must be elevated;
//                            runs Reboot_NoPassword.bat hidden
//    Relogon.exe /task /noreboot     worker without the final reboot (testing)
//    Relogon.exe /task /verbose      worker with a visible console (debugging;
//                            asks UAC if started without administrator rights)
//    Relogon.exe /selftest    write a diagnostic report to
//                            %TEMP%\RelogonSelfTest.log and exit
//
//  The exe has NO requireAdministrator manifest on purpose: that is what
//  keeps the double-click free of a UAC prompt.  Only the copy that the
//  scheduled task starts gets the administrator token.
// ============================================================================

using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Relogon")]
[assembly: System.Reflection.AssemblyProduct("Relogon")]
[assembly: System.Reflection.AssemblyDescription("Restart without a password prompt")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.0")]

static class Program
{
    const string TaskName = "Relogon";

    static readonly string BaseDir = AppDomain.CurrentDomain.BaseDirectory;
    static readonly string Engine  = Path.Combine(BaseDir, "Reboot_NoPassword.bat");
    static readonly string LogFile = Path.Combine(Path.GetTempPath(), "Relogon.log");

    // Console tools (schtasks.exe, cmd.exe, reg.exe ...) write localized text in
    // the OEM code page (e.g. CP866 on Russian Windows).  Redirected streams are
    // decoded as ANSI by default, which turns that text into mojibake.
    [DllImport("kernel32.dll")]
    static extern uint GetOEMCP();
    static readonly Encoding Oem = Encoding.GetEncoding((int)GetOEMCP());

    [STAThread]
    static int Main(string[] args)
    {
        bool task = false, noReboot = false, verbose = false, selfTest = false;

        foreach (string arg in args)
        {
            switch (arg.ToLowerInvariant())
            {
                case "/task":
                case "/elevated":
                    task = true;
                    break;
                case "/noreboot":
                    noReboot = true;
                    break;
                case "/verbose":
                    verbose = true;
                    break;
                case "/selftest":
                    selfTest = true;
                    break;
                // /run, /silent, /help and anything else: default behaviour
            }
        }

        if (selfTest) return SelfTest();
        if (task || verbose) return RunWorker(noReboot, verbose);
        return TriggerTask();
    }

    // ------------------------------------------------------------------
    //  Worker entry: make sure we have administrator rights, then run
    //  the engine.  In verbose mode the exe elevates itself (UAC) and shows
    //  the engine output so the password can be entered.
    // ------------------------------------------------------------------
    static int RunWorker(bool noReboot, bool verbose)
    {
        if (!IsElevated())
        {
            if (verbose) return ElevateWorker(noReboot);
            Log("ERROR: /task was started without administrator rights - refusing.");
            return 1;
        }
        return RunEngine(noReboot, verbose);
    }

    static int ElevateWorker(bool noReboot)
    {
        string arguments = "/task /verbose" + (noReboot ? " /noreboot" : "");
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName           = Application.ExecutablePath,
                Arguments          = arguments,
                WorkingDirectory   = BaseDir,
                UseShellExecute    = true,
                Verb               = "runas",
                WindowStyle        = ProcessWindowStyle.Normal
            };
            using (Process p = Process.Start(psi))
            {
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            Log("ERROR: administrator rights were not granted: " + ex.Message);
            return 1;
        }
    }

    // ------------------------------------------------------------------
    //  Trigger: start the scheduled task
    // ------------------------------------------------------------------
    static int TriggerTask()
    {
        string output;
        int code = RunHidden(Path.Combine(Environment.SystemDirectory, "schtasks.exe"),
                             "/run /tn \"" + TaskName + "\"", out output);

        if (code == 0) return 0;

        ShowError("The scheduled task \"" + TaskName + "\" could not be started.\n\n" +
                  "Install the Relogon entries with Install.cmd first.\n\n" +
                  (string.IsNullOrEmpty(output) ? "" : output.Trim()));
        return 1;
    }

    // ------------------------------------------------------------------
    //  Worker: run the engine with the credentials of this process
    // ------------------------------------------------------------------
    static int RunEngine(bool noReboot, bool verbose)
    {
        if (!File.Exists(Engine))
        {
            Log("ERROR: engine not found: " + Engine);
            return 1;
        }

        if (!IsElevated())
        {
            // Internal mode: never show a prompt, just refuse and log.
            Log("ERROR: /task was started without administrator rights - refusing.");
            return 1;
        }

        string engineArgs = verbose ? "/elevated /verbose" : "/elevated /silent";
        if (noReboot) engineArgs += " /noreboot";

        string cmdArgs = "/c \"" + Quote(Engine) + " " + engineArgs + "\"";
        int exitCode = RunEngineProcess(cmdArgs, verbose);

        if (exitCode == 2)
        {
            MessageBox.Show(
                "No usable stored password.\n\n" +
                "Run Relogon.exe /verbose once, accept the UAC prompt and enter the password, then try again.",
                "Relogon", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        else if (exitCode != 0)
        {
            MessageBox.Show(
                "The restart failed (exit code " + exitCode + ").\n\n" +
                "See the log:\n" + LogFile,
                "Relogon", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
        return exitCode;
    }

    static int RunEngineProcess(string cmdArgs, bool verbose)
    {
        var psi = new ProcessStartInfo
        {
            FileName               = Path.Combine(Environment.SystemDirectory, "cmd.exe"),
            Arguments              = cmdArgs,
            WorkingDirectory       = BaseDir,
            UseShellExecute        = verbose,
            CreateNoWindow         = !verbose,
            WindowStyle            = verbose ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden
        };

        if (verbose)
        {
            using (Process p = Process.Start(psi))
            {
                p.WaitForExit();
                return p.ExitCode;
            }
        }

        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError  = true;
        psi.StandardOutputEncoding = Oem;
        psi.StandardErrorEncoding  = Oem;

        using (Process p = new Process())
        using (var log = new StreamWriter(LogFile, false, new UTF8Encoding(false)))
        {
            p.StartInfo = psi;
            log.WriteLine("=== Relogon {0:yyyy-MM-dd HH:mm:ss} ===", DateTime.Now);
            log.WriteLine("engine: " + Engine);

            object gate = new object();
            p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
            {
                if (e.Data != null) { lock (gate) { log.WriteLine(e.Data); } }
            };
            p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
            {
                if (e.Data != null) { lock (gate) { log.WriteLine(e.Data); } }
            };

            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            p.WaitForExit();
            p.WaitForExit();        // second call: flush the async readers

            log.WriteLine("exit code: " + p.ExitCode);
            return p.ExitCode;
        }
    }

    // ------------------------------------------------------------------
    //  Self test: read-only diagnostics, written to %TEMP%
    // ------------------------------------------------------------------
    static int SelfTest()
    {
        var sb = new StringBuilder();
        sb.AppendLine("Relogon self-test " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
        sb.AppendLine("base dir   : " + BaseDir);
        sb.AppendLine("elevated   : " + IsElevated());
        sb.AppendLine("OS         : " + Environment.OSVersion);
        sb.AppendLine("64-bit OS  : " + Environment.Is64BitOperatingSystem);
        sb.AppendLine("CLR        : " + Environment.Version);
        sb.AppendLine();

        string[] files =
        {
            "Relogon.exe", "Reboot_NoPassword.bat", "Autologon64.exe", "session.cred"
        };

        foreach (string name in files)
        {
            string path = Path.Combine(BaseDir, name);
            if (!File.Exists(path))
            {
                sb.AppendLine(string.Format("{0,-24} MISSING", name));
                continue;
            }
            using (SHA256 sha = SHA256.Create())
            using (FileStream fs = File.OpenRead(path))
            {
                string hash = BitConverter.ToString(sha.ComputeHash(fs)).Replace("-", "");
                sb.AppendLine(string.Format("{0,-24} {1,10} bytes  SHA256 {2}",
                              name, new FileInfo(path).Length, hash));
            }
        }

        sb.AppendLine();
        string output;
        int code = RunHidden(Path.Combine(Environment.SystemDirectory, "schtasks.exe"),
                             "/query /tn \"" + TaskName + "\" /fo LIST", out output);
        sb.AppendLine("task \"" + TaskName + "\" query exit code: " + code);
        if (!string.IsNullOrEmpty(output)) sb.AppendLine(output.Trim());

        string installed = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "Relogon", "Relogon.exe");
        sb.AppendLine();
        sb.AppendLine("installed worker: " + installed);
        sb.AppendLine("installed worker exists: " + File.Exists(installed));

        string report = Path.Combine(Path.GetTempPath(), "RelogonSelfTest.log");
        File.WriteAllText(report, sb.ToString(), new UTF8Encoding(false));
        return 0;
    }

    // ------------------------------------------------------------------
    //  Helpers
    // ------------------------------------------------------------------
    static bool IsElevated()
    {
        using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
            return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
    }

    static int RunHidden(string file, string arguments, out string output)
    {
        var sb = new StringBuilder();
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName               = file,
                Arguments              = arguments,
                UseShellExecute        = false,
                CreateNoWindow         = true,
                WindowStyle            = ProcessWindowStyle.Hidden,
                RedirectStandardOutput = true,
                RedirectStandardError  = true,
                StandardOutputEncoding = Oem,
                StandardErrorEncoding  = Oem
            };
            using (Process p = Process.Start(psi))
            {
                p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
                {
                    if (e.Data != null) lock (sb) { sb.AppendLine(e.Data); }
                };
                p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
                {
                    if (e.Data != null) lock (sb) { sb.AppendLine(e.Data); }
                };
                p.BeginOutputReadLine();
                p.BeginErrorReadLine();
                if (!p.WaitForExit(15000))
                {
                    try { p.Kill(); } catch { }
                    output = "timeout";
                    return 1;
                }
                output = sb.ToString();
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            output = ex.Message;
            return 1;
        }
    }

    static string Quote(string value)
    {
        return "\"" + value + "\"";
    }

    static void Log(string message)
    {
        try
        {
            File.AppendAllText(LogFile,
                string.Format("[{0:yyyy-MM-dd HH:mm:ss}] {1}{2}",
                              DateTime.Now, message, Environment.NewLine));
        }
        catch { }
    }

    static void ShowError(string message)
    {
        Log("ERROR: " + message.Replace(Environment.NewLine, " | "));
        try
        {
            MessageBox.Show(message, "Relogon",
                            MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
        catch { }
    }
}
