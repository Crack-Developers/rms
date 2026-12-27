// CampBee RMS single-click Windows launcher.
// Starts the bundled Node.js backend silently on http://127.0.0.1:3001 (if not already running),
// waits for /health, opens the Flutter desktop app, and shuts down the backend when the app exits.
using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Threading;
using System.Windows.Forms;

namespace CampBeeLauncher
{
    internal static class Program
    {
        private const int DefaultPort = 3001;
        private static readonly int[] CandidatePorts = new[] { 3001, 3011, 3012, 3013, 3014, 3015, 3016, 3017, 3018, 3019, 3020 };

        [STAThread]
        private static int Main()
        {
            bool createdNew;
            using (var mutex = new Mutex(true, "Local\\CampBeeRMSLauncher", out createdNew))
            {
                if (!createdNew)
                {
                    MessageBox.Show(
                        "CampBee RMS is already running.",
                        "CampBee RMS",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Information
                    );
                    return 0;
                }

                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string appExe = Path.Combine(baseDir, "app", "campbee_rms.exe");
                string nodeExe = Path.Combine(baseDir, "runtime", "node.exe");
                string backendDir = Path.Combine(baseDir, "backend");
                string backendEntry = Path.Combine(backendDir, "dist", "server.js");
                string envFile = Path.Combine(backendDir, ".env");
                string envExample = Path.Combine(backendDir, ".env.example");
                string dataDir = Path.Combine(backendDir, "data");
                string logFile = Path.Combine(dataDir, "server.log");

                if (!File.Exists(appExe))
                {
                    MessageBox.Show(
                        "Desktop executable not found:\n" + appExe,
                        "CampBee RMS",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                    return 1;
                }

                if (!File.Exists(nodeExe) || !File.Exists(backendEntry))
                {
                    MessageBox.Show(
                        "Bundled backend files not found in:\n" + backendDir,
                        "CampBee RMS",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                    return 1;
                }

                Directory.CreateDirectory(dataDir);
                if (!File.Exists(envFile) && File.Exists(envExample))
                {
                    File.Copy(envExample, envFile);
                }

                Process backendProc = null;
                StreamWriter logWriter = null;
                bool startedBackend = false;

                try
                {
                    int activePort = DefaultPort;
                    int defaultState = CheckBackendHealth(DefaultPort);

                    if (defaultState == 1)
                    {
                        activePort = DefaultPort;
                    }
                    else
                    {
                        // Pick the first free port (prefer 3001, otherwise seamlessly fall back to 3011..3020)
                        int chosenPort = -1;
                        foreach (int port in CandidatePorts)
                        {
                            int st = CheckBackendHealth(port);
                            if (st == 1)
                            {
                                activePort = port;
                                chosenPort = 0; // already running CampBee RMS
                                break;
                            }
                            if (st == 0)
                            {
                                chosenPort = port;
                                break;
                            }
                        }

                        if (chosenPort == -1)
                        {
                            MessageBox.Show(
                                "Could not find an available local port (tried 3001 and 3011-3020).\n\n" +
                                "Please close other local server apps and reopen CampBee RMS.",
                                "CampBee RMS",
                                MessageBoxButtons.OK,
                                MessageBoxIcon.Error
                            );
                            return 1;
                        }

                        if (chosenPort > 0)
                        {
                            activePort = chosenPort;
                            logWriter = new StreamWriter(logFile, true);
                            logWriter.AutoFlush = true;
                            logWriter.WriteLine("=== CampBee RMS backend starting on port " + activePort + " at " + DateTime.Now.ToString("o") + " ===");

                            var psi = new ProcessStartInfo
                            {
                                FileName = nodeExe,
                                Arguments = "\"dist\\server.js\"",
                                WorkingDirectory = backendDir,
                                UseShellExecute = false,
                                CreateNoWindow = true,
                                WindowStyle = ProcessWindowStyle.Hidden,
                                RedirectStandardOutput = true,
                                RedirectStandardError = true
                            };
                            psi.EnvironmentVariables["PORT"] = activePort.ToString();

                            backendProc = new Process { StartInfo = psi };
                            backendProc.OutputDataReceived += (s, e) =>
                            {
                                if (e.Data != null && logWriter != null)
                                {
                                    lock (logWriter) { logWriter.WriteLine(e.Data); }
                                }
                            };
                            backendProc.ErrorDataReceived += (s, e) =>
                            {
                                if (e.Data != null && logWriter != null)
                                {
                                    lock (logWriter) { logWriter.WriteLine("[ERR] " + e.Data); }
                                }
                            };

                            backendProc.Start();
                            backendProc.BeginOutputReadLine();
                            backendProc.BeginErrorReadLine();
                            startedBackend = true;

                            bool ready = false;
                            for (int i = 0; i < 40; i++)
                            {
                                if (backendProc.HasExited)
                                {
                                    break;
                                }
                                if (CheckBackendHealth(activePort) == 1)
                                {
                                    ready = true;
                                    break;
                                }
                                Thread.Sleep(500);
                            }

                            if (!ready)
                            {
                                MessageBox.Show(
                                    "CampBee RMS backend failed to start on port " + activePort + " within 20 seconds.\nCheck log file:\n" + logFile,
                                    "CampBee RMS",
                                    MessageBoxButtons.OK,
                                    MessageBoxIcon.Error
                                );
                                return 1;
                            }
                        }
                    }

                    string serverUrl = "http://127.0.0.1:" + activePort;
                    EnsureFirewallRule(nodeExe, dataDir);
                    var appPsi = new ProcessStartInfo
                    {
                        FileName = appExe,
                        Arguments = "--server-url=" + serverUrl,
                        WorkingDirectory = Path.GetDirectoryName(appExe),
                        UseShellExecute = false
                    };
                    using (var appProc = Process.Start(appPsi))
                    {
                        if (appProc != null)
                        {
                            appProc.WaitForExit();
                        }
                    }
                }
                catch (Exception ex)
                {
                    MessageBox.Show(
                        "Failed to launch CampBee RMS:\n" + ex.Message,
                        "CampBee RMS",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                    return 1;
                }
                finally
                {
                    if (startedBackend && backendProc != null && !backendProc.HasExited)
                    {
                        try
                        {
                            backendProc.Kill();
                            backendProc.WaitForExit(3000);
                        }
                        catch
                        {
                            // ignore shutdown race
                        }
                    }
                    if (logWriter != null)
                    {
                        try { logWriter.Dispose(); } catch { }
                    }
                    if (backendProc != null)
                    {
                        backendProc.Dispose();
                    }
                }
            }

            return 0;
        }

        // Best-effort one-time Windows Firewall setup for portable ZIP installs.
        // The Inno Setup installer adds these rules automatically during setup.
        private static void EnsureFirewallRule(string nodeExe, string dataDir)
        {
            try
            {
                string marker = Path.Combine(dataDir, ".firewall-prompted");
                if (HasFirewallRule("CampBee RMS Backend") || HasFirewallRule("CampBee RMS Backend (TCP 3001)"))
                {
                    return;
                }
                if (File.Exists(marker))
                {
                    return;
                }
                File.WriteAllText(marker, DateTime.UtcNow.ToString("o"));

                var choice = MessageBox.Show(
                    "Allow waiter phones on your restaurant Wi-Fi to connect to CampBee RMS?\n\n" +
                    "Click Yes to automatically add the Windows Firewall rule for ports 3001 and 3011-3020 (recommended).",
                    "CampBee RMS — Wi-Fi Setup",
                    MessageBoxButtons.YesNo,
                    MessageBoxIcon.Question
                );
                if (choice != DialogResult.Yes)
                {
                    return;
                }

                string cmd = "/c netsh advfirewall firewall delete rule name=\"CampBee RMS Backend\" >nul 2>&1"
                    + " & netsh advfirewall firewall add rule name=\"CampBee RMS Backend\" dir=in action=allow protocol=TCP localport=3001,3011-3020 profile=any"
                    + " & netsh advfirewall firewall delete rule name=\"CampBee RMS Node Runtime\" >nul 2>&1"
                    + " & netsh advfirewall firewall add rule name=\"CampBee RMS Node Runtime\" dir=in action=allow program=\"" + nodeExe + "\" profile=any";

                var psi = new ProcessStartInfo
                {
                    FileName = "cmd.exe",
                    Arguments = cmd,
                    Verb = "runas",
                    UseShellExecute = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                using (var p = Process.Start(psi))
                {
                    if (p != null) p.WaitForExit(15000);
                }
            }
            catch
            {
                // Never block desktop POS startup if UAC is canceled or unavailable.
            }
        }

        private static bool HasFirewallRule(string ruleName)
        {
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "netsh.exe",
                    Arguments = "advfirewall firewall show rule name=\"" + ruleName + "\"",
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true
                };
                using (var p = Process.Start(psi))
                {
                    if (p == null) return false;
                    p.StandardOutput.ReadToEnd();
                    p.StandardError.ReadToEnd();
                    p.WaitForExit(3000);
                    return p.ExitCode == 0;
                }
            }
            catch
            {
                return false;
            }
        }

        // Returns: 1 = CampBee RMS healthy, 2 = foreign/older server responding on port, 0 = nothing listening
        private static int CheckBackendHealth(int port)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + port + "/health");
                req.Proxy = null; // Never route loopback health checks through a system HTTP proxy
                req.Timeout = 1000;
                req.ReadWriteTimeout = 1000;
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    if (resp.StatusCode != HttpStatusCode.OK)
                    {
                        return 2;
                    }
                    using (var stream = resp.GetResponseStream())
                    {
                        if (stream == null) return 2;
                        using (var reader = new StreamReader(stream))
                        {
                            string body = reader.ReadToEnd();
                            if (body.Contains("\"setupRequired\"") && body.Contains("\"dbIntegrity\""))
                            {
                                return 1;
                            }
                            return 2;
                        }
                    }
                }
            }
            catch (WebException ex)
            {
                if (ex.Response != null)
                {
                    ex.Response.Close();
                    return 2;
                }
                return 0;
            }
            catch
            {
                return 0;
            }
        }
    }
}
