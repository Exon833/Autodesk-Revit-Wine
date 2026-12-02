// Test helper: sends clicks, keys and a clipboard paste to the installer window of one process, or captures it.
// Uses XSendEvent rather than XTEST: under XWayland, XTEST clicks go through libei to wherever the real
// pointer is, so they cannot target our window reliably; XSendEvent reaches the window directly on X11 and XWayland.
//
//   gui_event_sender PID click X Y [BUTTON]       press and release a mouse button at window coordinates
//   gui_event_sender PID key KEYSYM [ctrl|shift]  press a key, e.g. "Return", "Tab", "u ctrl"
//   gui_event_sender PID paste TEXT               own CLIPBOARD with TEXT, press Ctrl+V, serve the window's request
//   gui_event_sender PID capture FILE.ppm         save what the window shows
//   gui_event_sender PID list                     print the process's visible windows (id, size, title)
// PID may also be a window id (0x...) from "list", to target a dialog instead of the largest window.
// Exit code 0 on success, 1 on failure (with a message on stderr).
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unistd.h>

// Finds the largest visible window whose _NET_WM_PID is processId (searching the whole tree, waiting up to
// 10 s for one to appear). Largest visible, because Wine programs such as Revit own many hidden helper windows.
static Window find_window_of_process(Display* display, long processId) {
    Atom pidAtom = XInternAtom(display, "_NET_WM_PID", False);
    for (int attempt = 0; attempt < 100; attempt++) {
        Window pending[4096], bestWindow = 0;
        long bestArea = -1;
        int pendingCount = 0;
        pending[pendingCount++] = DefaultRootWindow(display);
        while (pendingCount > 0) {
            Window current = pending[--pendingCount];
            Atom type; int format; unsigned long count, bytesLeft; unsigned char* data = nullptr;
            if (XGetWindowProperty(display, current, pidAtom, 0, 1, False, XA_CARDINAL, &type, &format, &count, &bytesLeft, &data) == Success && data) {
                long foundProcessId = count == 1 ? *(long*)data : -1;
                XFree(data);
                XWindowAttributes attributes{};
                if (foundProcessId == processId && XGetWindowAttributes(display, current, &attributes) &&
                    attributes.map_state == IsViewable && (long)attributes.width * attributes.height > bestArea) {
                    bestArea = (long)attributes.width * attributes.height;
                    bestWindow = current;
                }
            }
            Window root, parent, *children = nullptr;
            unsigned int childCount = 0;
            if (XQueryTree(display, current, &root, &parent, &children, &childCount)) {
                for (unsigned int i = 0; i < childCount && pendingCount < 4096; i++) pending[pendingCount++] = children[i];
                if (children) XFree(children);
            }
        }
        if (bestWindow) return bestWindow;
        usleep(100000);
    }
    return 0;
}

// Sends a key press and release with the given modifier mask.
static void send_key(Display* display, Window window, KeySym keySymbol, unsigned int modifiers) {
    XEvent event{};
    event.xkey.type = KeyPress;
    event.xkey.display = display;
    event.xkey.window = window;
    event.xkey.root = DefaultRootWindow(display);
    event.xkey.time = CurrentTime;
    event.xkey.state = modifiers;
    event.xkey.keycode = XKeysymToKeycode(display, keySymbol);
    event.xkey.same_screen = True;
    XSendEvent(display, window, True, KeyPressMask, &event);
    event.xkey.type = KeyRelease;
    XSendEvent(display, window, True, KeyReleaseMask, &event);
    XFlush(display);
}

// Saves the window contents as a binary PPM.
static bool capture_window(Display* display, Window window, const char* path) {
    XWindowAttributes attributes{};
    if (!XGetWindowAttributes(display, window, &attributes)) return false;
    XImage* image = XGetImage(display, window, 0, 0, (unsigned)attributes.width, (unsigned)attributes.height, AllPlanes, ZPixmap);
    if (!image) return false;
    FILE* file = std::fopen(path, "wb");
    if (!file) { XDestroyImage(image); return false; }
    std::fprintf(file, "P6\n%d %d\n255\n", attributes.width, attributes.height);
    for (int y = 0; y < attributes.height; y++)
        for (int x = 0; x < attributes.width; x++) {
            unsigned long pixel = XGetPixel(image, x, y);   // 24/32-bit TrueColor: 0xRRGGBB
            unsigned char rgb[3] = {(unsigned char)(pixel >> 16), (unsigned char)(pixel >> 8), (unsigned char)pixel};
            std::fwrite(rgb, 1, 3, file);
        }
    std::fclose(file);
    XDestroyImage(image);
    return true;
}

// Owns CLIPBOARD with `text`, presses Ctrl+V in the window and answers its conversion request (up to 5 s).
static bool paste_text(Display* display, Window window, const std::string& text) {
    Window owner = XCreateSimpleWindow(display, DefaultRootWindow(display), 0, 0, 1, 1, 0, 0, 0);
    Atom clipboard = XInternAtom(display, "CLIPBOARD", False), utf8String = XInternAtom(display, "UTF8_STRING", False);
    XSetSelectionOwner(display, clipboard, owner, CurrentTime);
    if (XGetSelectionOwner(display, clipboard) != owner) { std::fprintf(stderr, "could not own CLIPBOARD\n"); return false; }
    send_key(display, window, XK_v, ControlMask);
    for (int waited = 0; waited < 500; waited++) {
        while (XPending(display)) {
            XEvent event;
            XNextEvent(display, &event);
            if (event.type != SelectionRequest) continue;
            XSelectionRequestEvent& request = event.xselectionrequest;
            XEvent reply{};
            reply.xselection.type = SelectionNotify;
            reply.xselection.requestor = request.requestor;
            reply.xselection.selection = request.selection;
            reply.xselection.target = request.target;
            reply.xselection.time = request.time;
            reply.xselection.property = None;
            if (request.target == utf8String) {
                XChangeProperty(display, request.requestor, request.property, utf8String, 8, PropModeReplace,
                                (const unsigned char*)text.data(), (int)text.size());
                reply.xselection.property = request.property;
            }
            XSendEvent(display, request.requestor, False, 0, &reply);
            XFlush(display);
            if (request.target == utf8String) { usleep(200000); return true; }
        }
        usleep(10000);
    }
    std::fprintf(stderr, "the window never asked for the clipboard\n");
    return false;
}

int main(int argc, char** argv) {
    if (argc < 3) { std::fprintf(stderr, "usage: see the comment at the top of gui_event_sender.cpp\n"); return 1; }
    Display* display = XOpenDisplay(nullptr);
    if (!display) { std::fprintf(stderr, "cannot open the display\n"); return 1; }
    std::string command = argv[2];
    if (command == "list") {
        Atom pidAtom = XInternAtom(display, "_NET_WM_PID", False);
        Window pending[4096];
        int pendingCount = 0;
        pending[pendingCount++] = DefaultRootWindow(display);
        while (pendingCount > 0) {
            Window current = pending[--pendingCount];
            Atom type; int format; unsigned long count, bytesLeft; unsigned char* data = nullptr;
            XWindowAttributes attributes{};
            if (XGetWindowProperty(display, current, pidAtom, 0, 1, False, XA_CARDINAL, &type, &format, &count, &bytesLeft, &data) == Success && data) {
                bool sameProcess = count == 1 && *(long*)data == std::atol(argv[1]);
                XFree(data);
                char* title = nullptr;
                if (sameProcess && XGetWindowAttributes(display, current, &attributes) && attributes.map_state == IsViewable) {
                    XFetchName(display, current, &title);
                    std::printf("0x%lx %dx%d+%d+%d %s\n", current, attributes.width, attributes.height, attributes.x, attributes.y, title ? title : "");
                    if (title) XFree(title);
                }
            }
            Window root, parent, *children = nullptr;
            unsigned int childCount = 0;
            if (XQueryTree(display, current, &root, &parent, &children, &childCount)) {
                for (unsigned int i = 0; i < childCount && pendingCount < 4096; i++) pending[pendingCount++] = children[i];
                if (children) XFree(children);
            }
        }
        return 0;
    }
    Window window = std::strncmp(argv[1], "0x", 2) == 0 ? (Window)std::strtoul(argv[1], nullptr, 16)
                                                        : find_window_of_process(display, std::atol(argv[1]));
    if (!window) { std::fprintf(stderr, "no window of process %s\n", argv[1]); return 1; }
    if (command == "click" && argc >= 5) {
        XEvent event{};
        event.xbutton.type = ButtonPress;
        event.xbutton.display = display;
        event.xbutton.window = window;
        event.xbutton.root = DefaultRootWindow(display);
        event.xbutton.time = CurrentTime;
        event.xbutton.x = std::atoi(argv[3]);
        event.xbutton.y = std::atoi(argv[4]);
        event.xbutton.button = argc >= 6 ? (unsigned)std::atoi(argv[5]) : Button1;
        event.xbutton.same_screen = True;
        XSendEvent(display, window, True, ButtonPressMask, &event);
        event.xbutton.type = ButtonRelease;
        XSendEvent(display, window, True, ButtonReleaseMask, &event);
        XFlush(display);
    } else if (command == "key" && argc >= 4) {
        KeySym keySymbol = XStringToKeysym(argv[3]);
        if (keySymbol == NoSymbol) { std::fprintf(stderr, "unknown keysym %s\n", argv[3]); return 1; }
        unsigned int modifiers = argc >= 5 && std::strcmp(argv[4], "ctrl") == 0 ? ControlMask
                               : argc >= 5 && std::strcmp(argv[4], "shift") == 0 ? ShiftMask : 0;
        send_key(display, window, keySymbol, modifiers);
    } else if (command == "paste" && argc >= 4) {
        if (!paste_text(display, window, argv[3])) return 1;
    } else if (command == "capture" && argc >= 4) {
        if (!capture_window(display, window, argv[3])) { std::fprintf(stderr, "capture failed\n"); return 1; }
    } else {
        std::fprintf(stderr, "unknown command %s\n", command.c_str());
        return 1;
    }
    XCloseDisplay(display);
    return 0;
}
