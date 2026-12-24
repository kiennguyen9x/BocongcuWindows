// Trinh khoi chay BoCongCuWindows.exe
// - Script BoCongCuWindows.ps1 duoc nhung san ben trong exe va chay NGAY TRONG tien trinh nay
//   bang thu vien PowerShell co san cua Windows (System.Management.Automation):
//   khong ghi file script ra dia, khong mo tien trinh powershell.exe an, khong dung tham so -ExecutionPolicy Bypass.
// - Quyen Administrator duoc xin qua manifest (requireAdministrator).
using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            string exePath = Assembly.GetExecutingAssembly().Location;

            string script;
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("BoCongCuWindows.ps1"))
            using (StreamReader r = new StreamReader(s, new UTF8Encoding(false), true))
            {
                script = r.ReadToEnd();
            }

            // Script dung bien nay de biet dang chay tu file exe (khoi dong cung Windows, tu cap nhat...)
            Environment.SetEnvironmentVariable("BOCONGCU_EXE", exePath);
            // Cho phep nap cac module he thong cua Windows (ScheduledTasks, NetTCPIP...) trong moi runspace
            // cua tien trinh nay. RemoteSigned: file tren may chay binh thuong, file tai tu Internet phai co chu ky.
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "RemoteSigned");
            Directory.SetCurrentDirectory(Path.GetDirectoryName(exePath));

            InitialSessionState iss = InitialSessionState.CreateDefault();
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                // Giao dien WinForms chay tren chinh luong STA nay
                rs.ApartmentState = System.Threading.ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddScript(script).AddParameter("NoElevate", true);
                    ps.Invoke();
                }
            }
            return 0;
        }
        catch (Exception ex)
        {
            string msg = ex.Message;
            RuntimeException rex = ex as RuntimeException;
            if (rex != null && rex.ErrorRecord != null && rex.ErrorRecord.InvocationInfo != null)
                msg += "\n\nDòng " + rex.ErrorRecord.InvocationInfo.ScriptLineNumber + ": " + rex.ErrorRecord.InvocationInfo.Line.Trim();
            MessageBox.Show("Bộ Công Cụ Windows gặp lỗi khi khởi động:\n\n" + msg,
                "Bộ Công Cụ Windows", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
