using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
namespace PearlPilot {
    public sealed class PowerDevice {
        public string Uuid, Name, Index, Interface = "NVML", Error = "";
        public double CurrentWatts, DefaultWatts, MinimumWatts, MaximumWatts;
        public double? PowerWatts;
        public bool Supported = true;
    }
    public static class NvmlPower {
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern IntPtr LoadLibraryEx(string path, IntPtr file, uint flags);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlInit_v2();
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlShutdown();
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetHandleByIndex_v2(uint index, out IntPtr device);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl, CharSet=CharSet.Ansi)] static extern int nvmlDeviceGetHandleByUUID(string uuid, out IntPtr device);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetUUID(IntPtr device, StringBuilder value, uint length);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetName(IntPtr device, StringBuilder value, uint length);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetPowerManagementLimit(IntPtr device, out uint value);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetPowerManagementDefaultLimit(IntPtr device, out uint value);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetPowerManagementLimitConstraints(IntPtr device, out uint min, out uint max);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceGetPowerUsage(IntPtr device, out uint value);
        [DllImport("nvml.dll", CallingConvention=CallingConvention.Cdecl)] static extern int nvmlDeviceSetPowerManagementLimit(IntPtr device, uint value);
        static readonly object Gate = new object();
        static IntPtr library;
        static void Check(int code) { if(code != 0) throw new InvalidOperationException("NVML error " + code + " (3: unsupported; 4: insufficient permissions)"); }
        static void Init() {
            if(library == IntPtr.Zero) {
                foreach(string path in new [] {
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "nvml.dll"),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "NVIDIA Corporation", "NVSMI", "nvml.dll") }) {
                    if(File.Exists(path)) library = LoadLibraryEx(path, IntPtr.Zero, 0x1100);
                    if(library != IntPtr.Zero) break;
                }
                if(library == IntPtr.Zero) throw new InvalidOperationException("NVIDIA NVML library unavailable.");
            }
            Check(nvmlInit_v2());
        }
        static IntPtr Handle(string id) {
            IntPtr device; uint index;
            Check(UInt32.TryParse(id, out index) ? nvmlDeviceGetHandleByIndex_v2(index, out device) : nvmlDeviceGetHandleByUUID(id, out device));
            return device;
        }
        public static PowerDevice Query(string id) {
            lock(Gate) {
                Init();
                try {
                    IntPtr device = Handle(id); uint current, defaults, min, max, power;
                    var uuid = new StringBuilder(96); var name = new StringBuilder(128);
                    Check(nvmlDeviceGetUUID(device, uuid, 96)); Check(nvmlDeviceGetName(device, name, 128));
                    Check(nvmlDeviceGetPowerManagementLimit(device, out current));
                    Check(nvmlDeviceGetPowerManagementDefaultLimit(device, out defaults));
                    Check(nvmlDeviceGetPowerManagementLimitConstraints(device, out min, out max));
                    var result = new PowerDevice { Uuid=uuid.ToString(), Name=name.ToString(), Index=id,
                        CurrentWatts=current/1000.0, DefaultWatts=defaults/1000.0, MinimumWatts=min/1000.0, MaximumWatts=max/1000.0 };
                    if(nvmlDeviceGetPowerUsage(device, out power)==0) result.PowerWatts=power/1000.0;
                    return result;
                } finally { nvmlShutdown(); }
            }
        }
        public static void Set(string uuid, double watts) {
            lock(Gate) { Init(); try { Check(nvmlDeviceSetPowerManagementLimit(Handle(uuid), checked((uint)Math.Round(watts*1000)))); } finally { nvmlShutdown(); } }
        }
    }
}
