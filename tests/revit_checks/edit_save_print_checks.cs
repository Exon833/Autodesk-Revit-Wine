// Revit add-in used by run_revit_checks.sh: once a project is open it edits, saves, re-opens and exports it
// through the Revit API (Revit under Wine ignores synthetic mouse and keyboard events) and then closes Revit.
// It never changes the opened project file: the first step saves a copy and all later steps work on that copy.
// Results: C:\users\Public\revit-check\edit-save-print.log with one "PASS name: details", "FAIL name: exception"
// or "SKIP name: reason" line per check, "DIALOG ..." for every dialog Revit showed meanwhile, and "DONE" last.
// Written in C# 5 because it is built with the .NET Framework compiler of the prefix (see run_revit_checks.sh).
using System;
using System.Collections.Generic;
using System.IO;
using Autodesk.Revit.DB;
using Autodesk.Revit.UI;
using Autodesk.Revit.UI.Events;

public class EditSavePrintChecksApplication : IExternalApplication
{
    private const string OutputFolder = @"C:\users\Public\revit-check";
    private const string LogPath = OutputFolder + @"\edit-save-print.log";
    private const double WallMoveDistanceInFeet = 5;
    private bool checksHaveStarted;

    public Result OnStartup(UIControlledApplication application)
    {
        if (Directory.Exists(OutputFolder)) Directory.Delete(OutputFolder, true);   // results of the previous run
        Directory.CreateDirectory(OutputFolder);
        WriteLogLine("STARTED " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
        application.Idling += RunChecksOnceAProjectIsOpen;
        application.DialogBoxShowing += LogAndAcceptDialog;
        return Result.Succeeded;
    }

    public Result OnShutdown(UIControlledApplication application)
    {
        return Result.Succeeded;
    }

    private static void WriteLogLine(string line)
    {
        File.AppendAllText(LogPath, line + "\r\n");
    }

    private static void RunCheck(string checkName, Func<string> check)
    {
        try { WriteLogLine("PASS " + checkName + ": " + check()); }
        catch (Exception exception) { WriteLogLine("FAIL " + checkName + ": " + exception.ToString().Replace("\r\n", " | ")); }
    }

    // A modal dialog would stop the checks forever (nobody is there to answer it): log it and answer OK.
    private void LogAndAcceptDialog(object sender, DialogBoxShowingEventArgs arguments)
    {
        if (!checksHaveStarted) return;
        TaskDialogShowingEventArgs taskDialog = arguments as TaskDialogShowingEventArgs;
        MessageBoxShowingEventArgs messageBox = arguments as MessageBoxShowingEventArgs;
        string message = taskDialog != null ? taskDialog.Message : messageBox != null ? messageBox.Message : "";
        WriteLogLine("DIALOG " + arguments.DialogId + ": " + message.Replace("\r", " ").Replace("\n", " "));
        arguments.OverrideResult(1);
    }

    private void RunChecksOnceAProjectIsOpen(object sender, IdlingEventArgs arguments)
    {
        UIApplication revit = (UIApplication)sender;
        if (checksHaveStarted) return;
        if (revit.ActiveUIDocument == null) { arguments.SetRaiseWithoutDelay(); return; }   // ask again soon
        checksHaveStarted = true;
        Document document = revit.ActiveUIDocument.Document;
        string editedCopyPath = OutputFolder + @"\edited-copy.rvt";
        string reopenedCopyPath = OutputFolder + @"\reopened-copy.rvt";

        RunCheck("save_as_copy", delegate
        {
            string originalPath = document.PathName;
            SaveAsOptions saveAsOptions = new SaveAsOptions();
            saveAsOptions.OverwriteExistingFile = true;
            if (document.IsWorkshared)
            {
                WorksharingSaveAsOptions worksharingOptions = new WorksharingSaveAsOptions();
                worksharingOptions.SaveAsCentral = true;
                saveAsOptions.SetWorksharingOptions(worksharingOptions);
            }
            document.SaveAs(editedCopyPath, saveAsOptions);
            return originalPath + " saved as " + DescribeFile(editedCopyPath);
        });
        if (!string.Equals(document.PathName, editedCopyPath, StringComparison.OrdinalIgnoreCase))
        {
            WriteLogLine("FAIL remaining_checks: skipped, they would change the opened project " + document.PathName);
        }
        else
        {
            RunChecksOnTheCopy(revit, document, reopenedCopyPath);
        }
        WriteLogLine("DONE");
        revit.PostCommand(RevitCommandId.LookupPostableCommandId(PostableCommand.ExitRevit));
    }

    private static void RunChecksOnTheCopy(UIApplication revit, Document document, string reopenedCopyPath)
    {
        ViewPlan floorPlan = (ViewPlan)FindFirstPrintableView(document, typeof(ViewPlan), ViewType.FloorPlan);
        string wallUniqueId = null;
        XYZ expectedWallStart = null;

        RunCheck("edit_create_wall", delegate
        {
            double elevation = floorPlan.GenLevel.Elevation;
            Line wallLine = Line.CreateBound(new XYZ(300, 300, elevation), new XYZ(320, 300, elevation));   // away from the building
            ChangeModel(document, "Create wall", delegate
            {
                wallUniqueId = Wall.Create(document, wallLine, floorPlan.GenLevel.Id, false).UniqueId;
            });
            expectedWallStart = WallStartPoint(document, wallUniqueId);
            return "wall " + wallUniqueId + " on level " + floorPlan.GenLevel.Name + " starts at " + expectedWallStart;
        });

        RunCheck("edit_move_wall", delegate
        {
            XYZ startBeforeMove = WallStartPoint(document, wallUniqueId);
            ChangeModel(document, "Move wall", delegate
            {
                ElementTransformUtils.MoveElement(document, document.GetElement(wallUniqueId).Id, new XYZ(0, WallMoveDistanceInFeet, 0));
            });
            expectedWallStart = WallStartPoint(document, wallUniqueId);
            if (Math.Abs(expectedWallStart.Y - startBeforeMove.Y - WallMoveDistanceInFeet) > 0.000001)
                throw new Exception("wall start is " + expectedWallStart + ", before the move " + startBeforeMove);
            return "wall moved from " + startBeforeMove + " to " + expectedWallStart;
        });

        RunCheck("save_and_reopen", delegate
        {
            document.Save();
            File.Copy(document.PathName, reopenedCopyPath, true);   // Revit cannot open a second copy of an open file
            Document reopenedDocument = revit.Application.OpenDocumentFile(reopenedCopyPath);
            try
            {
                XYZ reopenedWallStart = WallStartPoint(reopenedDocument, wallUniqueId);
                if (!reopenedWallStart.IsAlmostEqualTo(expectedWallStart))
                    throw new Exception("wall start in the re-opened file is " + reopenedWallStart + ", expected " + expectedWallStart);
                return DescribeFile(reopenedCopyPath) + " re-opened, wall found at " + reopenedWallStart;
            }
            finally { reopenedDocument.Close(false); }
        });

        View sheet = FindFirstPrintableView(document, typeof(ViewSheet), ViewType.DrawingSheet);
        View threeDimensionalView = FindFirstPrintableView(document, typeof(View3D), ViewType.ThreeD);
        RunCheck("export_pdf_sheet", delegate { return ExportPdf(document, "sheet", sheet); });
        RunCheck("export_pdf_floor_plan", delegate { return ExportPdf(document, "floor-plan", floorPlan); });
        RunCheck("export_image_sheet", delegate { return ExportImage(document, "image-sheet", sheet); });
        RunCheck("export_image_floor_plan", delegate { return ExportImage(document, "image-floor-plan", floorPlan); });
        RunCheck("export_image_3d_view", delegate { return ExportImage(document, "image-3d", threeDimensionalView); });

        string printerName = "";
        try { printerName = document.PrintManager.PrinterName; } catch (Exception) { }   // Revit refuses without a printer
        if (printerName == "") WriteLogLine("SKIP print_to_file: Wine shows no printer (it lists the printers of the host's CUPS)");
        else RunCheck("print_to_file", delegate { return PrintToFile(document, sheet); });
        if (document.IsModified) document.Save();   // otherwise Revit would ask whether to save when it closes
    }

    private static void ChangeModel(Document document, string transactionName, Action change)
    {
        using (Transaction transaction = new Transaction(document, transactionName))
        {
            transaction.Start();
            change();
            if (transaction.Commit() != TransactionStatus.Committed)
                throw new Exception("transaction \"" + transactionName + "\" ended as " + transaction.GetStatus());
        }
    }

    private static XYZ WallStartPoint(Document document, string wallUniqueId)
    {
        Element wall = document.GetElement(wallUniqueId);
        if (wall == null) throw new Exception("wall " + wallUniqueId + " is not in " + document.PathName);
        return ((LocationCurve)wall.Location).Curve.GetEndPoint(0);
    }

    private static View FindFirstPrintableView(Document document, Type viewClass, ViewType viewType)
    {
        foreach (View view in new FilteredElementCollector(document).OfClass(viewClass))
            if (!view.IsTemplate && view.ViewType == viewType && view.CanBePrinted) return view;
        return null;   // the checks that need it then fail with a NullReferenceException in the log
    }

    private static string DescribeFile(string path)
    {
        return path + " (" + new FileInfo(path).Length + " bytes)";
    }

    private static string ExportPdf(Document document, string fileName, View view)
    {
        PDFExportOptions pdfOptions = new PDFExportOptions();
        pdfOptions.FileName = fileName;
        pdfOptions.Combine = true;   // one file with exactly the given name
        List<ElementId> viewIds = new List<ElementId>();
        viewIds.Add(view.Id);
        if (!document.Export(OutputFolder, viewIds, pdfOptions)) throw new Exception("Document.Export returned false");
        string pdfPath = OutputFolder + "\\" + fileName + ".pdf";
        if (!File.ReadAllText(pdfPath).StartsWith("%PDF-")) throw new Exception(pdfPath + " does not start with %PDF-");
        return "\"" + view.Name + "\" exported to " + DescribeFile(pdfPath);
    }

    // Classic printing through the Windows printer driver (Wine: PostScript made by wineps.drv). The job goes
    // to a file, never to the printer: Wine's spooler writes a job that names an output file to that file.
    private static string PrintToFile(Document document, View view)
    {
        PrintManager printManager = document.PrintManager;
        printManager.PrintToFile = true;
        printManager.PrintToFileName = OutputFolder + @"\printed.prn";   // Revit keeps the folder and names the file itself
        printManager.Apply();
        if (!printManager.SubmitPrint(view)) throw new Exception("PrintManager.SubmitPrint returned false");
        string[] printedPaths = Directory.GetFiles(OutputFolder, "*.prn");
        if (printedPaths.Length == 0) throw new Exception("PrintManager.SubmitPrint wrote no .prn file");
        return "\"" + view.Name + "\" printed with " + printManager.PrinterName + " to " + DescribeFile(printedPaths[0]);
    }

    private static string ExportImage(Document document, string fileNamePrefix, View view)
    {
        ImageExportOptions imageOptions = new ImageExportOptions();
        List<ElementId> viewIds = new List<ElementId>();
        viewIds.Add(view.Id);
        imageOptions.ExportRange = ExportRange.SetOfViews;
        imageOptions.SetViewsAndSheets(viewIds);
        imageOptions.FilePath = OutputFolder + "\\" + fileNamePrefix;   // Revit appends the view name and ".png"
        imageOptions.HLRandWFViewsFileType = ImageFileType.PNG;
        imageOptions.ShadowViewsFileType = ImageFileType.PNG;
        imageOptions.ZoomType = ZoomFitType.FitToPage;
        imageOptions.PixelSize = 2000;
        document.ExportImage(imageOptions);
        string[] imagePaths = Directory.GetFiles(OutputFolder, fileNamePrefix + "*.png");
        if (imagePaths.Length == 0) throw new Exception("Document.ExportImage wrote no " + fileNamePrefix + "*.png");
        return "\"" + view.Name + "\" exported to " + DescribeFile(imagePaths[0]);
    }
}
