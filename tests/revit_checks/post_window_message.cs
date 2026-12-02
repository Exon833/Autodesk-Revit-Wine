// Posts a window message to the first visible top-level window whose title contains a text:
//   post_window_message.exe "title text" MESSAGE WPARAM      (numbers in decimal; WM_COMMAND=273, WM_CLOSE=16)
using System;
using System.Runtime.InteropServices;
using System.Text;
class PostMessageTool
{
    delegate bool EnumWindowsCallback(IntPtr window, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsCallback callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int length);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    static int Main(string[] arguments)
    {
        IntPtr found = IntPtr.Zero;
        string foundTitle = "";
        EnumWindows(delegate (IntPtr window, IntPtr parameter)
        {
            StringBuilder title = new StringBuilder(512);
            GetWindowText(window, title, title.Capacity);
            if (!IsWindowVisible(window) || title.ToString().IndexOf(arguments[0]) < 0) return true;
            found = window; foundTitle = title.ToString();
            return false;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) { Console.WriteLine("no visible window with title containing: " + arguments[0]); return 1; }
        PostMessage(found, uint.Parse(arguments[1]), (IntPtr)long.Parse(arguments[2]), IntPtr.Zero);
        Console.WriteLine("posted message " + arguments[1] + " (" + arguments[2] + ") to \"" + foundTitle + "\"");
        return 0;
    }
}
