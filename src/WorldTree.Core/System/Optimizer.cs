using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;

namespace WorldTree.Core.SystemInfo;

public sealed record HardwareProfile(string Os, int LogicalCores, double TotalRamGb, string? GpuName, double? GpuVramGb, bool CudaCapable, double DiskFreeGb, double DiskTotalGb);
public sealed record SystemMetrics(double CpuPercent, double RamUsedGb, double RamTotalGb, double? GpuPercent, double? GpuMemUsedGb, double DiskFreeGb, double ProcessRamMb, string Ts);

public sealed record PerformancePreset(string Name, int Workers, string ReasoningModel, string VisionModel, string WhisperModel, int VideoFrameSampleSeconds, string Notes);

/// <summary>OPTIMIZER: hardware detection, presets, live metrics and real benchmarks (never promised numbers).</summary>
public static class Optimizer
{
    public static HardwareProfile Detect(string dataPath)
    {
        var (gpu, vram) = NvidiaGpu();
        var root = Path.GetPathRoot(Path.GetFullPath(dataPath)) ?? "/";
        double free = 0, total = 0;
        try { var d = new DriveInfo(root); free = d.AvailableFreeSpace / 1e9; total = d.TotalSize / 1e9; } catch { }
        return new HardwareProfile(RuntimeInformation.OSDescription, Environment.ProcessorCount, Math.Round(TotalRamBytes() / 1073741824.0, 1), gpu, vram, gpu is not null, Math.Round(free, 1), Math.Round(total, 1));
    }

    /// <summary>Presets tuned for the reference machine (i7, 16 GB RAM, GT 1030 2 GB): GT 1030-class cards cannot hold 3B+ models, so inference is CPU-first with partial offload.</summary>
    public static PerformancePreset Preset(string name, HardwareProfile hw) => name.ToLowerInvariant() switch
    {
        "eco" => new("ECO", 1, "qwen2.5:1.5b-instruct-q4_K_M", "moondream:1.8b", "ggml-tiny.en", 30, "Lowest RAM/CPU. Small quantized models, one worker."),
        "max" or "research_max" => new("RESEARCH MAX", Math.Clamp(hw.LogicalCores / 2, 2, 6), hw.TotalRamGb >= 15 ? "qwen2.5:7b-instruct-q4_K_M" : "qwen2.5:3b-instruct-q4_K_M", "llava-phi3:3.8b", "ggml-base.en", 5,
            "Uses more cores and the largest model that fits in RAM. GPU offload only if VRAM allows; thermal/memory guards still apply."),
        _ => new("BALANCED", Math.Clamp(hw.LogicalCores / 4, 1, 3), "qwen2.5:3b-instruct-q4_K_M", "moondream:1.8b", "ggml-base.en", 10, "Moderate concurrency with automatic throttling."),
    };

    public static long TotalRamBytes()
    {
        if (OperatingSystem.IsWindows()) { var m = new MEMORYSTATUSEX(); return GlobalMemoryStatusEx(m) ? (long)m.ullTotalPhys : 0; }
        if (File.Exists("/proc/meminfo")) return MemInfo("MemTotal") * 1024;
        return GC.GetGCMemoryInfo().TotalAvailableMemoryBytes;
    }

    private static long AvailRamBytes()
    {
        if (OperatingSystem.IsWindows()) { var m = new MEMORYSTATUSEX(); return GlobalMemoryStatusEx(m) ? (long)m.ullAvailPhys : 0; }
        if (File.Exists("/proc/meminfo")) return MemInfo("MemAvailable") * 1024;
        return 0;
    }

    private static long MemInfo(string key)
    {
        foreach (var l in File.ReadLines("/proc/meminfo"))
            if (l.StartsWith(key + ":")) return long.Parse(l.Split(' ', StringSplitOptions.RemoveEmptyEntries)[1], CultureInfo.InvariantCulture);
        return 0;
    }

    private static (ulong Idle, ulong Total)? _lastCpu;

    public static SystemMetrics Sample(string dataPath)
    {
        double cpu = 0;
        var now = CpuTimes();
        if (now is { } n && _lastCpu is { } l && n.Total > l.Total) cpu = 100.0 * (1 - (double)(n.Idle - l.Idle) / (n.Total - l.Total));
        _lastCpu = now;
        var total = TotalRamBytes(); var avail = AvailRamBytes();
        var (gpuPct, gpuMem) = NvidiaUtil();
        double free = 0;
        try { free = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(dataPath))!).AvailableFreeSpace / 1e9; } catch { }
        return new SystemMetrics(Math.Round(Math.Clamp(cpu, 0, 100), 1), Math.Round((total - avail) / 1073741824.0, 2), Math.Round(total / 1073741824.0, 2), gpuPct, gpuMem,
            Math.Round(free, 1), Math.Round(Process.GetCurrentProcess().WorkingSet64 / 1048576.0, 1), DateTimeOffset.UtcNow.ToString("O"));
    }

    private static (ulong Idle, ulong Total)? CpuTimes()
    {
        try
        {
            if (OperatingSystem.IsWindows())
                return GetSystemTimes(out var idle, out var kernel, out var user) ? (idle.Value, kernel.Value + user.Value) : null; // kernel includes idle
            if (File.Exists("/proc/stat"))
            {
                var parts = File.ReadLines("/proc/stat").First().Split(' ', StringSplitOptions.RemoveEmptyEntries).Skip(1).Select(ulong.Parse).ToArray();
                var idleAll = parts[3] + (parts.Length > 4 ? parts[4] : 0);
                return (idleAll, (ulong)parts.Aggregate(0UL, (a, b) => a + b));
            }
        }
        catch { }
        return null;
    }

    private static (string?, double?) NvidiaGpu()
    {
        var o = Run("nvidia-smi", "--query-gpu=name,memory.total --format=csv,noheader,nounits");
        if (o is null) return (null, null);
        var p = o.Split('\n')[0].Split(',');
        return (p[0].Trim(), p.Length > 1 && double.TryParse(p[1].Trim(), CultureInfo.InvariantCulture, out var mb) ? Math.Round(mb / 1024, 1) : null);
    }

    private static (double?, double?) NvidiaUtil()
    {
        var o = Run("nvidia-smi", "--query-gpu=utilization.gpu,memory.used --format=csv,noheader,nounits");
        if (o is null) return (null, null);
        var p = o.Split('\n')[0].Split(',');
        return (double.TryParse(p[0].Trim(), CultureInfo.InvariantCulture, out var u) ? u : null, p.Length > 1 && double.TryParse(p[1].Trim(), CultureInfo.InvariantCulture, out var m) ? Math.Round(m / 1024, 2) : null);
    }

    private static string? Run(string exe, string args)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(exe, args) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true });
            if (p is null) return null;
            var o = p.StandardOutput.ReadToEnd();
            return p.WaitForExit(4000) && p.ExitCode == 0 ? o.Trim() : null;
        }
        catch { return null; }
    }

    [StructLayout(LayoutKind.Sequential)] private struct FILETIME { public uint Low; public uint High; public readonly ulong Value => ((ulong)High << 32) | Low; }
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetSystemTimes(out FILETIME idle, out FILETIME kernel, out FILETIME user);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    private sealed class MEMORYSTATUSEX
    {
        public uint dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>();
        public uint dwMemoryLoad; public ulong ullTotalPhys; public ulong ullAvailPhys; public ulong ullTotalPageFile; public ulong ullAvailPageFile;
        public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)] private static extern bool GlobalMemoryStatusEx([In, Out] MEMORYSTATUSEX buffer);
}
