using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class ZeroPlayerMeasurementDesktop : IDisposable
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct StartupInfo
    {
        public int size;
        public string reserved, desktop, title;
        public int x, y, xSize, ySize, columns, rows, attributes, flags;
        public short showWindow, reservedBytes;
        public IntPtr reservedPointer, input, output, error;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ProcessInformation
    {
        public IntPtr process, thread;
        public int id, threadId;
    }

    [DllImport("user32.dll", EntryPoint = "CreateDesktopW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr devMode, uint flags, uint access, IntPtr security);

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("kernel32.dll", EntryPoint = "CreateProcessW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string executable, StringBuilder commandLine, IntPtr processSecurity,
        IntPtr threadSecurity, bool inheritHandles, uint flags, IntPtr environment, string directory,
        ref StartupInfo startup, out ProcessInformation result);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);

    readonly string name = "ZeroPlayerPhaseTwo_" + Guid.NewGuid().ToString("N");
    IntPtr desktop;

    public ZeroPlayerMeasurementDesktop()
    {
        const uint createWindow = 0x2;
        const uint readObjects = 0x1;
        const uint writeObjects = 0x80;
        int error = 0;
        var creator = new Thread(() =>
        {
            desktop = CreateDesktop(name, IntPtr.Zero, IntPtr.Zero, 0, createWindow | readObjects | writeObjects, IntPtr.Zero);
            if (desktop == IntPtr.Zero)
                error = Marshal.GetLastWin32Error();
        });
        creator.Start();
        creator.Join();
        if (desktop == IntPtr.Zero)
            throw new Win32Exception(error);
    }

    static string Quote(string value)
    {
        if (value.Contains("\"") || value.EndsWith("\\", StringComparison.Ordinal))
            throw new ArgumentException("Unexpected test argument", nameof(value));
        return "\"" + value + "\"";
    }

    public Process Start(string executable, string directory, string[] args)
    {
        const uint createNoConsole = 0x08000000;
        var command = new StringBuilder(string.Join(" ", new[] { executable }.Concat(args).Select(Quote)));
        var startup = new StartupInfo { size = Marshal.SizeOf<StartupInfo>(), desktop = name };
        if (!CreateProcess(executable, command, IntPtr.Zero, IntPtr.Zero, false, createNoConsole,
            IntPtr.Zero, directory, ref startup, out ProcessInformation info))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        try
        {
            var process = Process.GetProcessById(info.id);
            _ = process.SafeHandle;
            return process;
        }
        finally
        {
            CloseHandle(info.thread);
            CloseHandle(info.process);
        }
    }

    public void Dispose()
    {
        if (desktop != IntPtr.Zero && !CloseDesktop(desktop))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        desktop = IntPtr.Zero;
    }
}
