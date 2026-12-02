// Clipboard paste into the text fields: Ctrl+V pastes CLIPBOARD, a middle click pastes PRIMARY (the selected text).
// X11 has no clipboard buffer: we ask the selection owner to convert the text into a property on our window,
// and the answer arrives later as a SelectionNotify event.
#include "installer_gui.h"
#include <X11/Xatom.h>

// Asks the owner of `selection` (CLIPBOARD or PRIMARY) for its text; the answer arrives in receive_clipboard_paste.
void request_clipboard_paste(GuiState& state, Atom selection) {
    bool focusedIsTextField = state.focusedWidget == WidgetId::InstallerField || state.focusedWidget == WidgetId::PrefixField;
    if (state.backendRunning || !focusedIsTextField) return;
    state.pasteTargetField = state.focusedWidget;
    XConvertSelection(state.display, selection, state.utf8StringAtom, state.pastePropertyAtom, state.window, CurrentTime);
    write_debug_log(state, "paste: requested UTF8_STRING from selection " + std::to_string(selection));
}

// Handles SelectionNotify: reads the converted text and appends it to the field that asked for it; returns true when changed.
bool receive_clipboard_paste(GuiState& state, const XSelectionEvent& event) {
    if (event.property == None) {
        // The owner can't give UTF8_STRING: ask once more for the older Latin-1 STRING type.
        if (event.target == state.utf8StringAtom) {
            XConvertSelection(state.display, event.selection, XA_STRING, state.pastePropertyAtom, state.window, CurrentTime);
            write_debug_log(state, "paste: UTF8_STRING refused, retrying with STRING");
        } else {
            state.statusText = "Nothing to paste: the clipboard holds no text.";
            write_debug_log(state, "paste: no text in the selection");
        }
        return true;
    }
    Atom type = None;
    int format = 0;
    unsigned long itemCount = 0, bytesLeft = 0;
    unsigned char* data = nullptr;
    XGetWindowProperty(state.display, state.window, state.pastePropertyAtom, 0, 65536, True, AnyPropertyType,
                       &type, &format, &itemCount, &bytesLeft, &data);
    std::string pasted = data && format == 8 ? std::string(reinterpret_cast<char*>(data), itemCount) : "";
    if (data) XFree(data);
    if (type == XInternAtom(state.display, "INCR", False)) {
        // shortcut: no INCR (chunked) transfers; owners only use them above ~256 KB, far more than any path.
        state.statusText = "The clipboard text is too large to paste.";
        write_debug_log(state, "paste: INCR transfer refused");
        return true;
    }
    // Paths are single lines: keep printable text and drop line breaks and other control characters.
    std::string cleaned;
    for (unsigned char character : pasted) if (character >= 32 && character != 127) cleaned.push_back((char)character);
    std::string& field = state.pasteTargetField == WidgetId::PrefixField ? state.prefixPath : state.installerPath;
    field += cleaned;
    if (state.pasteTargetField == WidgetId::PrefixField) state.revitInstalled = is_revit_installed(expand_home_directory(state.prefixPath));
    write_debug_log(state, "paste: \"" + cleaned + "\" into " + (state.pasteTargetField == WidgetId::PrefixField ? "prefix" : "installer") + " field");
    return true;
}
