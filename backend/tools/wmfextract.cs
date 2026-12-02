// wmfextract.exe CABDIR OUTDIR REGEX
// Rebuilds files of an unpacked Windows update cabinet (Microsoft "express" layout:
// numbered PA30 delta blobs plus _manifest_.cix.xml) whose component folder matches
// REGEX, into OUTDIR\component\file. Used by install.sh to take Windows PowerShell 5.1
// out of Microsoft's WMF 5.1 package. Every rebuilt file is checked against the
// SHA-256 in the index. Compiled with the prefix's csc.exe; needs Microsoft's msdelta.dll
// beside it (install.sh fetches it from Windows 7 SP1; Wine's ApplyDeltaB is unimplemented).
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Xml;

class WmfExtract
{
    [StructLayout(LayoutKind.Sequential)]
    struct DeltaInput { public IntPtr Start; public UIntPtr Size; public int Editable; }
    [StructLayout(LayoutKind.Sequential)]
    struct DeltaOutput { public IntPtr Start; public UIntPtr Size; }
    [DllImport("msdelta.dll", SetLastError = true)]
    static extern bool ApplyDeltaB(long applyFlags, DeltaInput source, DeltaInput delta, out DeltaOutput target);
    [DllImport("msdelta.dll")]
    static extern bool DeltaFree(IntPtr memory);

    static string cabDirectory;
    static Dictionary<string, XmlElement> filesById = new Dictionary<string, XmlElement>();
    static Dictionary<string, byte[]> rebuiltById = new Dictionary<string, byte[]>();

    // Applies one PA30 delta to a basis (empty for self-contained blobs).
    static byte[] ApplyDelta(byte[] basis, byte[] delta)
    {
        GCHandle basisHandle = GCHandle.Alloc(basis, GCHandleType.Pinned), deltaHandle = GCHandle.Alloc(delta, GCHandleType.Pinned);
        try
        {
            DeltaInput source = new DeltaInput { Start = basis.Length > 0 ? basisHandle.AddrOfPinnedObject() : IntPtr.Zero, Size = (UIntPtr)basis.Length };
            DeltaInput patch = new DeltaInput { Start = deltaHandle.AddrOfPinnedObject(), Size = (UIntPtr)delta.Length };
            DeltaOutput target;
            if (!ApplyDeltaB(0, source, patch, out target))
                throw new IOException("ApplyDeltaB failed, error " + Marshal.GetLastWin32Error());
            byte[] result = new byte[(int)target.Size];
            Marshal.Copy(target.Start, result, 0, result.Length);
            DeltaFree(target.Start);
            return result;
        }
        finally { basisHandle.Free(); deltaHandle.Free(); }
    }

    // Rebuilds the file with the given index id (following its basis chain) and verifies its hash.
    static byte[] Rebuild(string id)
    {
        byte[] content;
        if (rebuiltById.TryGetValue(id, out content)) return content;
        XmlElement file = filesById[id];
        XmlElement delta = file["Delta"], source = delta["Source"], basis = delta["Basis"];
        byte[] blob = File.ReadAllBytes(Path.Combine(cabDirectory, source.GetAttribute("name")));
        content = source.GetAttribute("type") == "RAW" ? blob
                : ApplyDelta(basis != null ? Rebuild(basis.GetAttribute("file")) : new byte[0], blob);
        string expected = file["Hash"].GetAttribute("value");
        string actual = BitConverter.ToString(SHA256.Create().ComputeHash(content)).Replace("-", "");
        if (!string.Equals(expected, actual, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("SHA-256 mismatch for " + file.GetAttribute("name"));
        rebuiltById[id] = content;
        return content;
    }

    static int Main(string[] arguments)
    {
        if (arguments.Length != 3) { Console.Error.WriteLine("usage: wmfextract CABDIR OUTDIR REGEX"); return 2; }
        cabDirectory = arguments[0];
        Regex wanted = new Regex(arguments[2], RegexOptions.IgnoreCase);
        XmlDocument index = new XmlDocument();
        index.Load(Path.Combine(cabDirectory, "_manifest_.cix.xml"));
        foreach (XmlNode node in index.DocumentElement["Files"].ChildNodes)
            if (node is XmlElement) filesById[((XmlElement)node).GetAttribute("id")] = (XmlElement)node;
        int written = 0, failed = 0;
        foreach (KeyValuePair<string, XmlElement> entry in filesById)
        {
            string name = entry.Value.GetAttribute("name");
            int separator = name.IndexOf('\\');
            if (separator < 0 || !wanted.IsMatch(name.Substring(0, separator))) continue;
            try
            {
                string target = Path.Combine(arguments[1], name);
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                File.WriteAllBytes(target, Rebuild(entry.Key));
                written++;
            }
            catch (Exception error) { Console.Error.WriteLine("FAILED " + name + ": " + error.Message); failed++; }
        }
        Console.WriteLine("wmfextract: " + written + " files written, " + failed + " failed");
        return failed == 0 && written > 0 ? 0 : 1;
    }
}
