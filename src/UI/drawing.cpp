// Drawing: basic shapes and text, the widgets, and the whole frame.
#include "installer_gui.h"
#include <cstdio>

// Fills a rectangle of the back buffer with a palette color.
void fill_rect(GuiState& state, Rect rect, const XftColor& color) {
    XSetForeground(state.display, state.graphicsContext, color.pixel);
    XFillRectangle(state.display, state.backBuffer, state.graphicsContext, rect.x, rect.y,
                   (unsigned)rect.width, (unsigned)rect.height);
}

// Draws a one-pixel rectangle outline on the back buffer.
void draw_rect_outline(GuiState& state, Rect rect, const XftColor& color) {
    XSetForeground(state.display, state.graphicsContext, color.pixel);
    XDrawRectangle(state.display, state.backBuffer, state.graphicsContext, rect.x, rect.y,
                   (unsigned)(rect.width - 1), (unsigned)(rect.height - 1));
}

// Draws UTF-8 text at a baseline on the back buffer.
void draw_text(GuiState& state, XftFont* font, const XftColor& color, int x, int baselineY, const std::string& text) {
    XftDrawStringUtf8(state.xftDraw, &color, font, x, baselineY, (const FcChar8*)text.c_str(), (int)text.size());
}

// Returns the advance width of a UTF-8 string in pixels.
int measure_text_width(GuiState& state, XftFont* font, const std::string& text) {
    XGlyphInfo extents{};
    XftTextExtentsUtf8(state.display, font, (const FcChar8*)text.c_str(), (int)text.size(), &extents);
    return extents.xOff;
}

// Draws the application icon: a dotted outline of a box (no generated artwork).
void draw_dotted_box_icon(GuiState& state, Rect rect, const XftColor& color) {
    XSetForeground(state.display, state.graphicsContext, color.pixel);
    XSetLineAttributes(state.display, state.graphicsContext, 2, LineOnOffDash, CapButt, JoinMiter);
    char dashes[] = {2, 2};
    XSetDashes(state.display, state.graphicsContext, 0, dashes, 2);
    XDrawRectangle(state.display, state.backBuffer, state.graphicsContext, rect.x + 1, rect.y + 1,
                   (unsigned)(rect.width - 2), (unsigned)(rect.height - 2));
    XSetLineAttributes(state.display, state.graphicsContext, 1, LineSolid, CapButt, JoinMiter);
}

// Draws a push button; disabled buttons are dimmed, primary ones use the accent color.
void draw_button(GuiState& state, Rect rect, const std::string& label, bool enabled, bool primary, bool hovered) {
    const Palette& p = state.palette;
    // Disabled: flat, sunken fill without a distinct outline, so it never looks clickable.
    const XftColor& background = !enabled ? p.fieldBackground : primary ? (hovered ? p.accentHover : p.accent)
                                                                        : (hovered ? p.border : p.panelBackground);
    fill_rect(state, rect, background);
    draw_rect_outline(state, rect, !enabled ? p.panelBackground : primary ? background : p.border);
    const XftColor& textColor = !enabled ? p.mutedText : primary ? p.accentText : p.text;
    int textWidth = measure_text_width(state, state.uiFont, label);
    int baseline = rect.y + (rect.height + state.uiFont->ascent - state.uiFont->descent) / 2;
    draw_text(state, state.uiFont, textColor, rect.x + (rect.width - textWidth) / 2, baseline, label);
}

// Draws a checkbox with its label to the right.
void draw_checkbox(GuiState& state, Rect box, const std::string& label, bool checked) {
    const Palette& p = state.palette;
    fill_rect(state, box, checked ? p.accent : p.fieldBackground);
    draw_rect_outline(state, box, checked ? p.accent : p.border);
    if (checked) {
        XSetForeground(state.display, state.graphicsContext, p.accentText.pixel);
        XSetLineAttributes(state.display, state.graphicsContext, 2, LineSolid, CapRound, JoinRound);
        XDrawLine(state.display, state.backBuffer, state.graphicsContext, box.x + 4, box.y + box.height / 2, box.x + box.width / 2 - 1, box.y + box.height - 5);
        XDrawLine(state.display, state.backBuffer, state.graphicsContext, box.x + box.width / 2 - 1, box.y + box.height - 5, box.x + box.width - 4, box.y + 4);
        XSetLineAttributes(state.display, state.graphicsContext, 1, LineSolid, CapButt, JoinMiter);
    }
    int baseline = box.y + (box.height + state.uiFont->ascent - state.uiFont->descent) / 2;
    draw_text(state, state.uiFont, p.text, box.x + box.width + 10, baseline, label);
}

// Draws a labelled single-line text field, showing the tail of long values and a caret when focused.
void draw_text_field(GuiState& state, Rect rect, const std::string& label, const std::string& value, bool focused) {
    const Palette& p = state.palette;
    draw_text(state, state.uiFont, p.mutedText, rect.x, rect.y - 8, label);
    fill_rect(state, rect, p.fieldBackground);
    draw_rect_outline(state, rect, focused ? p.accent : p.border);
    std::string shown = value;
    int available = rect.width - 20;
    bool trimmed = false;
    while (!shown.empty() && measure_text_width(state, state.uiFont, "\u2026" + shown) > available) { shown.erase(0, 1); trimmed = true; }
    if (trimmed) shown = "\u2026" + shown;
    int baseline = rect.y + (rect.height + state.uiFont->ascent - state.uiFont->descent) / 2;
    draw_text(state, state.uiFont, p.text, rect.x + 10, baseline, shown);
    if (focused) {
        int caretX = rect.x + 10 + measure_text_width(state, state.uiFont, shown) + 1;
        fill_rect(state, {caretX, rect.y + 8, 2, rect.height - 16}, p.text);
    }
}

// Renders the whole window into the back buffer and copies it to the screen.
void draw_frame(GuiState& state) {
    const Palette& p = state.palette;
    const int width = state.windowWidth, height = state.windowHeight, margin = 20;
    fill_rect(state, {0, 0, width, height}, p.windowBackground);

    // Title bar with our own icon, title, minimize and close.
    Rect titleBar = layout_rect(state, WidgetId::TitleBar);
    fill_rect(state, titleBar, p.titleBarBackground);
    draw_dotted_box_icon(state, {12, 10, 16, 16}, p.text);
    draw_text(state, state.titleFont, p.text, 38, (kTitleBarHeight + state.titleFont->ascent - state.titleFont->descent) / 2, kWindowTitle);
    Rect minimize = layout_rect(state, WidgetId::MinimizeButton), close = layout_rect(state, WidgetId::CloseButton);
    if (state.hoveredWidget == WidgetId::MinimizeButton) fill_rect(state, minimize, p.panelBackground);
    if (state.hoveredWidget == WidgetId::CloseButton) fill_rect(state, close, p.danger);
    XSetForeground(state.display, state.graphicsContext, p.text.pixel);
    XSetLineAttributes(state.display, state.graphicsContext, 2, LineSolid, CapButt, JoinMiter);
    int cx = minimize.x + minimize.width / 2, cy = kTitleBarHeight / 2;
    XDrawLine(state.display, state.backBuffer, state.graphicsContext, cx - 6, cy + 4, cx + 6, cy + 4);
    cx = close.x + close.width / 2;
    XDrawLine(state.display, state.backBuffer, state.graphicsContext, cx - 6, cy - 6, cx + 6, cy + 6);
    XDrawLine(state.display, state.backBuffer, state.graphicsContext, cx - 6, cy + 6, cx + 6, cy - 6);
    XSetLineAttributes(state.display, state.graphicsContext, 1, LineSolid, CapButt, JoinMiter);

    draw_text(state, state.uiFont, p.mutedText, margin, 62,
              "Installs Autodesk Revit 2027 into a Wine prefix with the Wine workarounds, then adds a launcher.");
    draw_text_field(state, layout_rect(state, WidgetId::InstallerField), "Autodesk installer (.exe)", state.installerPath,
                    state.focusedWidget == WidgetId::InstallerField);
    draw_button(state, layout_rect(state, WidgetId::BrowseButton), "Browse…", !state.backendRunning, false,
                state.hoveredWidget == WidgetId::BrowseButton);
    draw_text_field(state, layout_rect(state, WidgetId::PrefixField), "Wine prefix (no spaces or colons)", state.prefixPath,
                    state.focusedWidget == WidgetId::PrefixField);
    draw_checkbox(state, layout_rect(state, WidgetId::DesktopCheckbox), "Add application menu entry and sign-in handler", state.addDesktopEntry);
    draw_checkbox(state, layout_rect(state, WidgetId::CleanCacheCheckbox), "Delete installer caches afterwards (frees about 27 GB)", state.cleanCacheAfterwards);

    bool canInstall = !state.backendRunning && state.missingHostRequirements.empty() &&
                      !state.installerPath.empty() && !state.prefixPath.empty();
    draw_button(state, layout_rect(state, WidgetId::CheckButton), "Check host", !state.backendRunning, false,
                state.hoveredWidget == WidgetId::CheckButton);
    draw_button(state, layout_rect(state, WidgetId::InstallButton), state.installSucceeded ? "Install again" : "Install", canInstall, true,
                state.hoveredWidget == WidgetId::InstallButton);
    draw_button(state, layout_rect(state, WidgetId::CancelButton), "Cancel", state.backendRunning, false,
                state.hoveredWidget == WidgetId::CancelButton);
    draw_button(state, layout_rect(state, WidgetId::LaunchButton), "Launch Revit", state.revitInstalled && !state.backendRunning, false,
                state.hoveredWidget == WidgetId::LaunchButton);

    // Keyboard focus ring on the focused checkbox or button.
    switch (state.focusedWidget) {
        case WidgetId::BrowseButton: case WidgetId::DesktopCheckbox: case WidgetId::CleanCacheCheckbox: case WidgetId::CheckButton:
        case WidgetId::InstallButton: case WidgetId::CancelButton: case WidgetId::LaunchButton: {
            Rect r = layout_rect(state, state.focusedWidget);
            draw_rect_outline(state, {r.x - 3, r.y - 3, r.width + 6, r.height + 6}, p.text);
            break;
        }
        default: break;
    }

    // Status line and step progress bar.
    const XftColor& statusColor = state.installFinished ? (state.installSucceeded ? p.success : p.danger) : p.text;
    std::string status = state.statusText;
    int statusWidth = width - 2 * margin - 90;   // room for the step label on the right
    bool statusTrimmed = false;
    while (!status.empty() && measure_text_width(state, state.uiFont, status + "\u2026") > statusWidth) { status.pop_back(); statusTrimmed = true; }
    draw_text(state, state.uiFont, statusColor, margin, 334, statusTrimmed ? status + "\u2026" : status);
    char stepLabel[32];
    std::snprintf(stepLabel, sizeof(stepLabel), "Step %d/%d", state.currentStep, kTotalInstallSteps);
    if (state.backendRunning || state.installFinished)
        draw_text(state, state.uiFont, p.mutedText, width - margin - measure_text_width(state, state.uiFont, stepLabel), 334, stepLabel);
    Rect track = {margin, 344, width - 2 * margin, 10};
    fill_rect(state, track, p.progressTrack);
    double fraction = state.installFinished ? 1.0 : state.backendRunning ? (state.currentStep - 0.5) / kTotalInstallSteps : 0.0;
    if (fraction > 0) fill_rect(state, {track.x, track.y, (int)(track.width * (fraction < 0.02 ? 0.02 : fraction)), track.height},
                                state.installFinished && !state.installSucceeded ? p.danger : state.installFinished ? p.success : p.accent);

    // Log pane: newest lines at the bottom, scrolled by logScrollOffset.
    Rect log = layout_rect(state, WidgetId::LogPane);
    fill_rect(state, log, p.panelBackground);
    draw_rect_outline(state, log, p.border);
    int lineHeight = state.monoFont->ascent + state.monoFont->descent + 2;
    int visibleLines = (log.height - 12) / lineHeight;
    int characterWidth = measure_text_width(state, state.monoFont, "0");
    int maxCharacters = characterWidth > 0 ? (log.width - 16) / characterWidth : 80;
    int total = (int)state.logLines.size();
    if (state.logScrollOffset > total - visibleLines) state.logScrollOffset = total - visibleLines < 0 ? 0 : total - visibleLines;
    int last = total - state.logScrollOffset;
    int first = last - visibleLines < 0 ? 0 : last - visibleLines;
    int baseline = log.y + 6 + state.monoFont->ascent;
    for (int i = first; i < last; i++) {
        const std::string& line = state.logLines[(size_t)i];
        const XftColor& color = line.rfind("ERROR", 0) == 0 ? p.danger : line.rfind("WARNING", 0) == 0 ? p.danger
                              : line.rfind("==>", 0) == 0 || line.rfind("Done:", 0) == 0 ? p.text : p.mutedText;
        draw_text(state, state.monoFont, color, log.x + 8, baseline, (int)line.size() > maxCharacters ? line.substr(0, (size_t)maxCharacters) : line);
        baseline += lineHeight;
    }
    if (state.logScrollOffset > 0) {
        char scrollNote[64];
        std::snprintf(scrollNote, sizeof(scrollNote), "%d more lines below", state.logScrollOffset);
        draw_text(state, state.uiFont, p.mutedText, log.x + log.width - 8 - measure_text_width(state, state.uiFont, scrollNote),
                  log.y + log.height - 8, scrollNote);
    }

    if (state.fileBrowserOpen) draw_file_browser(state);

    XCopyArea(state.display, state.backBuffer, state.window, state.graphicsContext, 0, 0, (unsigned)width, (unsigned)height, 0, 0);
    XFlush(state.display);
}
