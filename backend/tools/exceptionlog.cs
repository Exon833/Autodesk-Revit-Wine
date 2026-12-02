// Debugging aid: a Revit add-in that logs every managed exception Revit throws, with the stack of
// the throwing code, to %REVIT_EXCEPTION_LOG% (default C:\users\Public\revit-exceptions.log).
// Revit's journal only names the exception type; this shows which code threw it.
// (A .NET startup hook would be simpler, but Revit loads .NET as a component and never runs one.)
//
// Build in the prefix with the .NET Framework compiler against .NET 10's own core library
// (D = C:\Program Files\dotnet\shared\Microsoft.NETCore.App\10.0.x, R = C:\Program Files\Autodesk\Revit 2027):
//   csc.exe /nologo /nostdlib /target:library /out:exceptionlog.dll /r:D\System.Private.CoreLib.dll
//           /r:D\System.Runtime.dll /r:W\WindowsBase.dll /r:R\RevitAPI.dll /r:R\RevitAPIUI.dll exceptionlog.cs
// (W = C:\Program Files\dotnet\shared\Microsoft.WindowsDesktop.App\10.0.x)
// Use: copy the DLL to C:\users\Public\revit-debug and a manifest naming it (AddInId, FullClassName
// ExceptionLogApplication) to C:\Program Files\Autodesk\Revit\Addins\2027; Revit asks once whether to load it.
using System;
using System.Diagnostics;
using System.Reflection;
using System.IO;
using System.Runtime.ExceptionServices;
using Autodesk.Revit.UI;

public class ExceptionLogApplication : IExternalApplication
{
    [ThreadStatic] private static bool isLogging;   // an exception inside the handler must not log itself again

    public Result OnStartup(UIControlledApplication application)
    {
        string logPath = Environment.GetEnvironmentVariable("REVIT_EXCEPTION_LOG") ?? @"C:\users\Public\revit-exceptions.log";
        File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " exception log started\r\n");
        AppDomain.CurrentDomain.FirstChanceException += delegate (object sender, FirstChanceExceptionEventArgs arguments)
        {
            if (isLogging) return;
            isLogging = true;
            try
            {
                Exception exception = arguments.Exception;
                File.AppendAllText(logPath, DateTime.Now.ToString("HH:mm:ss.fff") + " thread " +
                    Environment.CurrentManagedThreadId + " " + exception.GetType().FullName + ": " + exception.Message +
                    "\r\n" + new StackTrace(1, false) + "----\r\n");
            }
            catch { }
            finally { isLogging = false; }
        };
        // A Dispatcher operation whose argument count does not match its delegate fails with
        // TargetParameterCountException when it runs; log who posted it (the run-time stack does not show it).
        System.Windows.Threading.Dispatcher.CurrentDispatcher.Hooks.OperationPosted += delegate (object sender, System.Windows.Threading.DispatcherHookEventArgs arguments)
        {
            try
            {
                Type operationType = arguments.Operation.GetType();
                BindingFlags fieldFlags = BindingFlags.Instance | BindingFlags.NonPublic;
                Delegate method = operationType.GetField("_method", fieldFlags).GetValue(arguments.Operation) as Delegate;
                int argumentCount = (int)operationType.GetField("_numArgs", fieldFlags).GetValue(arguments.Operation);
                if (method == null) return;
                int parameterCount = method.GetType().GetMethod("Invoke").GetParameters().Length;
                if (argumentCount == parameterCount || (argumentCount == -1 && parameterCount == 0)) return;
                File.AppendAllText(logPath, DateTime.Now.ToString("HH:mm:ss.fff") + " MISMATCHED DISPATCHER OPERATION: " +
                    method.Method.DeclaringType + "." + method.Method.Name + " (delegate " + method.GetType() + ", " +
                    parameterCount + " parameters) posted with " + argumentCount + " arguments by:\r\n" + new StackTrace(1, false) + "----\r\n");
            }
            catch (Exception exception)
            {
                File.AppendAllText(logPath, "dispatcher hook failed: " + exception.Message + "\r\n");
            }
        };
        return Result.Succeeded;
    }

    public Result OnShutdown(UIControlledApplication application)
    {
        return Result.Succeeded;
    }
}
