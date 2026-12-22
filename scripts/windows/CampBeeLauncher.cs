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
        private const string HealthUrl = "http://127.0.0.1:3001/health";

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
                    int healthState = CheckBackendHealth();
                    if (healthState == 2)
                    {
                        MessageBox.Show(
                            "Another application or an older backend (for example campee-backend / campee-service) is already running on port 3001.\n\n" +
                            "Please stop that old process in Task Manager or Windows Services, then reopen CampBee RMS.",
                            "CampBee RMS — Port 3001 In Use",
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Warning
                        );
                        return 1;
                    }

                    if (healthState == 0)
                    {
                        logWriter = new StreamWriter(logFile, true);
                        logWriter.AutoFlush = true;
                        logWriter.WriteLine("=== CampBee RMS backend starting " + DateTime.Now.ToString("o") + " ===");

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
                            if (CheckBackendHealth() == 1)
                            {
                                ready = true;
                                break;
                            }
                            Thread.Sleep(500);
                        }

                        if (!ready)
                        {
                            MessageBox.Show(
                                "CampBee RMS backend failed to start within 20 seconds.\nCheck log file:\n" + logFile,
                                "CampBee RMS",
                                MessageBoxButtons.OK,
                                MessageBoxIcon.Error
                            );
                            return 1;
                        }
                    }

                    var appPsi = new ProcessStartInfo
                    {
                        FileName = appExe,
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

        // Returns: 1 = CampBee RMS healthy, 2 = foreign/older server responding on 3001, 0 = nothing listening
        private static int CheckBackendHealth()
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(HealthUrl);
                req.Timeout = 1200;
                req.ReadWriteTimeout = 1200;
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
