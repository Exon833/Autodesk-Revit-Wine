/*
 * mpr.dll proxy that patches two Wine gaps into the process that loads it.
 * Placed next to ODIS's install_manager.exe during install (install.sh) and in
 * the AutoCAD program folder at runtime (acad.sh); acad.exe imports MPR.dll.
 *
 * 1. Wine's RegLoadAppKeyW is a stub: it returns ERROR_SUCCESS with a fake handle
 *    (0xdeadbeef), so ODIS's AdIX handler fails writing each package's registry
 *    (installer error 4000, "hrOpenVirtualKey" 0x80070006). It is patched with a
 *    working version that loads the hive into a private key under HKEY_USERS via
 *    RegLoadKeyW and opens it. (The binary hive itself is converted to Wine's
 *    format by installshim.so inside wineserver.)
 *
 * 2. AutoCAD loads ribbon/status-bar icons from URIs like
 *    "res:///%prodname%btn.xmx/$10/$RCDATA_16_OPEN". Wine's urlmon
 *    IInternetSecurityManager::MapUrlToZone returns URLZONE_INVALID (-1) for a
 *    res: URI with an empty host, and WPF turns that into
 *    SecurityException("The URI specified is invalid"): no ribbon and ~30
 *    "Failed to get status bar item" assertions. MapUrlToZone is wrapped so
 *    that an invalid zone for a res: URI becomes URLZONE_INTERNET (3), which
 *    makes WPF fetch it through AutoCAD's own res: WebRequest handler; every
 *    other answer is passed through unchanged.
 *
 * 3. Revit's DesktopMFC.dll imports user32's SetDialogControlDpiChangeBehavior,
 *    which Wine (11.23) does not export: the loader binds it to a stub that ends
 *    Revit ("unimplemented function ... aborting") as soon as a dialog-hosted view
 *    opens. Its import slots for the four Windows 10 dialog DPI functions are
 *    pointed at replacements below. Wine never changes a window's DPI while it is
 *    shown, so storing nothing and reporting the default behaviour is correct.
 *
 * 4. SQL Server LocalDB's SqlUserInstance.dll (loaded into Revit by the Steel
 *    Connections add-in) creates a named pipe and calls DisconnectNamedPipe on it
 *    before any client connects. Windows accepts that; Wine (11.23) fails it with
 *    ERROR_PIPE_LISTENING, so starting a LocalDB instance fails ("Unexpected error
 *    occurred inside a LocalDB instance API method call"), SteelConnections2027
 *    never starts and Revit waits forever opening a model that has steel.
 *    DisconnectNamedPipe is patched to treat a listening pipe as disconnected.
 *
 * Every real MPR export is forwarded to Wine's own mpr.dll (forwarders.c is
 * generated from it by gen_forwarders.py), so programs that load this proxy
 * keep working.
 */
#include <windows.h>
#include <winternl.h>
#include <winioctl.h>

static LONG counter;

static void enable_privilege(const WCHAR *name)
{
    HANDLE token;
    TOKEN_PRIVILEGES tp;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token)) return;
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    if (LookupPrivilegeValueW(NULL, name, &tp.Privileges[0].Luid))
        AdjustTokenPrivileges(token, FALSE, &tp, 0, NULL, NULL);
    CloseHandle(token);
}

static void put_hex(WCHAR *p, DWORD v)
{
    static const WCHAR hex[] = L"0123456789abcdef";
    for (int i = 7; i >= 0; i--) { p[i] = hex[v & 15]; v >>= 4; }
}

static LSTATUS WINAPI fixed_RegLoadAppKeyW(const WCHAR *file, HKEY *result, REGSAM sam,
                                           DWORD options, DWORD reserved)
{
    WCHAR name[] = L"AppKey_00000000_00000000";
    LSTATUS ret;

    (void)options;
    if (!file || !result || reserved) return ERROR_INVALID_PARAMETER;
    *result = NULL;
    enable_privilege(L"SeRestorePrivilege");
    enable_privilege(L"SeBackupPrivilege");
    put_hex(name + 7, GetCurrentProcessId());
    put_hex(name + 16, (DWORD)InterlockedIncrement(&counter));
    ret = RegLoadKeyW(HKEY_USERS, name, file);
    if (ret) return ret;
    return RegOpenKeyExW(HKEY_USERS, name, 0, sam ? sam : KEY_ALL_ACCESS, result);
}

static void patch(void *target, void *replacement)
{
    /* mov rax, imm64 ; jmp rax */
    unsigned char code[12] = { 0x48, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xe0 };
    ULONG_PTR addr = (ULONG_PTR)replacement;
    DWORD old;
    if (!target) return;
    for (int i = 0; i < 8; i++) code[2 + i] = (unsigned char)(addr >> (8 * i));
    if (!VirtualProtect(target, sizeof(code), PAGE_EXECUTE_READWRITE, &old)) return;
    for (int i = 0; i < (int)sizeof(code); i++) ((unsigned char *)target)[i] = code[i];
    VirtualProtect(target, sizeof(code), old, &old);
    FlushInstructionCache(GetCurrentProcess(), target, sizeof(code));
}

static NTSTATUS disconnect_pipe(HANDLE pipe)
{
    IO_STATUS_BLOCK io_status;
    return NtFsControlFile(pipe, 0, NULL, NULL, &io_status, FSCTL_PIPE_DISCONNECT, NULL, 0, NULL, 0);
}

/* Same as Wine's kernelbase DisconnectNamedPipe, except for a pipe nobody has
 * connected to yet: Windows disconnects it, so it stops accepting clients until
 * ConnectNamedPipe (LocalDB reserves its pipe name that way, and sqlservr.exe
 * refuses to start if a client can still connect to it). Wine can only
 * disconnect a connected pipe, so a client is connected first and dropped.
 * shortcut: the client may land on another listening instance of the same name;
 * fine for LocalDB's single instance, upgrade if a program needs more. */
static BOOL WINAPI fixed_DisconnectNamedPipe(HANDLE pipe)
{
    const NTSTATUS status_pipe_listening = (NTSTATUS)0xC00000B3;
    NTSTATUS status = disconnect_pipe(pipe);
    if (status == status_pipe_listening) {
        struct { DWORD length; WCHAR name[MAX_PATH]; } name_info;   /* FILE_NAME_INFO, name relative to \\.\pipe */
        WCHAR client_path[MAX_PATH + 10] = L"\\\\.\\pipe";
        HANDLE client;
        int length = 8;
        status = 0;   /* as on Windows, even if the pipe can't be emptied */
        if (GetFileInformationByHandleEx(pipe, FileNameInfo, &name_info, sizeof(name_info)) &&
            name_info.length / sizeof(WCHAR) < MAX_PATH) {
            for (DWORD i = 0; i < name_info.length / sizeof(WCHAR); i++) client_path[length++] = name_info.name[i];
            client_path[length] = 0;
            client = CreateFileW(client_path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
            if (client != INVALID_HANDLE_VALUE) { disconnect_pipe(pipe); CloseHandle(client); }
        }
    }
    if (status) { SetLastError(RtlNtStatusToDosError(status)); return FALSE; }
    return TRUE;
}

static void install(void)
{
    static const WCHAR *mods[] = { L"kernelbase.dll", L"advapi32.dll" };
    void *done[2] = { 0 };
    for (int i = 0; i < 2; i++) {
        HMODULE m = LoadLibraryW(mods[i]);
        void *p = m ? (void *)GetProcAddress(m, "RegLoadAppKeyW") : NULL;
        if (p && p != done[0]) { patch(p, (void *)fixed_RegLoadAppKeyW); done[i] = p; }
    }
    /* kernel32's DisconnectNamedPipe forwards to kernelbase's. */
    patch((void *)GetProcAddress(LoadLibraryW(L"kernelbase.dll"), "DisconnectNamedPipe"),
          (void *)fixed_DisconnectNamedPipe);
}

#include "forwarders.c"

static DWORD WINAPI not_supported(void) { return ERROR_NOT_SUPPORTED; }

static void resolve_forwarders(HINSTANCE self)
{
    WCHAR path[MAX_PATH];
    HMODULE real;
    UINT n = GetSystemDirectoryW(path, MAX_PATH - 10);
    const WCHAR *name = L"\\mpr.dll";
    for (int i = 0; name[i]; i++) path[n++] = name[i];
    path[n] = 0;
    real = LoadLibraryW(path);
    if (real == self) real = NULL;
    for (int i = 0; i < FWD_COUNT; i++) {
        void *p = real ? (void *)GetProcAddress(real, fwd_names[i]) : NULL;
        fwd_table[i] = p ? p : (void *)not_supported;
    }
}

/* ---- 2. MapUrlToZone for res: URIs ---- */

typedef HRESULT (WINAPI *MapUrlToZone_fn)(void *self, const WCHAR *url, DWORD *zone, DWORD flags);
static MapUrlToZone_fn real_MapUrlToZone;

static int is_res_uri(const WCHAR *url)
{
    return url && (url[0] | 0x20) == 'r' && (url[1] | 0x20) == 'e' && (url[2] | 0x20) == 's' && url[3] == ':';
}

static HRESULT WINAPI fixed_MapUrlToZone(void *self, const WCHAR *url, DWORD *zone, DWORD flags)
{
    HRESULT hr = real_MapUrlToZone(self, url, zone, flags);
    /* URLZONE_INTERNET, as Wine already answers for res:// URIs with a host.
     * Not LOCAL_MACHINE: WPF's BitmapDecoder only opens real file paths in that
     * zone and would leave the stream null; in other zones it fetches custom
     * URIs through WebRequest, i.e. AutoCAD's ResWebRequest handler. */
    if (SUCCEEDED(hr) && zone && *zone == (DWORD)-1 && is_res_uri(url))
        *zone = 3;
    return hr;
}

/* All security manager objects share urlmon's static vtable; patch its
 * MapUrlToZone slot (IUnknown x3, SetSecuritySite, GetSecuritySite, MapUrlToZone). */
static DWORD WINAPI install_zone_fix(void *arg)
{
    HRESULT (WINAPI *create)(void *, void **, DWORD);
    HMODULE m = LoadLibraryW(L"urlmon.dll");
    void *mgr = NULL, **vtbl;
    DWORD old;
    (void)arg;
    create = m ? (void *)GetProcAddress(m, "CoInternetCreateSecurityManager") : NULL;
    if (!create || FAILED(create(NULL, &mgr, 0)) || !mgr) return 0;
    vtbl = *(void ***)mgr;
    if (vtbl[5] != (void *)fixed_MapUrlToZone &&
        VirtualProtect(&vtbl[5], sizeof(void *), PAGE_READWRITE, &old)) {
        real_MapUrlToZone = (MapUrlToZone_fn)vtbl[5];
        vtbl[5] = (void *)fixed_MapUrlToZone;
        VirtualProtect(&vtbl[5], sizeof(void *), old, &old);
    }
    ((ULONG (WINAPI *)(void *))vtbl[2])(mgr);   /* Release */
    return 0;
}

/* ---- 3. dialog DPI functions missing from Wine's user32 ---- */

static BOOL WINAPI fixed_SetDialogDpiChangeBehavior(HWND dialog, UINT mask, UINT values)
{ (void)dialog; (void)mask; (void)values; return TRUE; }
static UINT WINAPI fixed_GetDialogDpiChangeBehavior(HWND dialog) { (void)dialog; return 0; }
static BOOL WINAPI fixed_SetDialogControlDpiChangeBehavior(HWND control, UINT mask, UINT values)
{ (void)control; (void)mask; (void)values; return TRUE; }
static UINT WINAPI fixed_GetDialogControlDpiChangeBehavior(HWND control) { (void)control; return 0; }

static int same_ascii_name(const char *a, const char *b, int ignore_case)
{
    for (; *a && *b; a++, b++)
        if (ignore_case ? (*a | 0x20) != (*b | 0x20) : *a != *b) return 0;
    return *a == *b;
}

/* Points module's user32 import slots for functions user32 lacks at the replacements.
 * Runs in DllMain: the static imports of Revit.exe (DesktopMFC.dll among them) are
 * bound before any DllMain is called. */
static void fill_missing_user32_imports(HMODULE module)
{
    static const struct { const char *name; void *replacement; } missing[] = {
        { "SetDialogDpiChangeBehavior", (void *)fixed_SetDialogDpiChangeBehavior },
        { "GetDialogDpiChangeBehavior", (void *)fixed_GetDialogDpiChangeBehavior },
        { "SetDialogControlDpiChangeBehavior", (void *)fixed_SetDialogControlDpiChangeBehavior },
        { "GetDialogControlDpiChangeBehavior", (void *)fixed_GetDialogControlDpiChangeBehavior },
    };
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    unsigned char *base = (unsigned char *)module;
    IMAGE_NT_HEADERS *nt;
    IMAGE_DATA_DIRECTORY *imports;
    IMAGE_IMPORT_DESCRIPTOR *descriptor;

    if (!module || !user32) return;
    nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    imports = &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!imports->VirtualAddress) return;
    for (descriptor = (IMAGE_IMPORT_DESCRIPTOR *)(base + imports->VirtualAddress); descriptor->Name; descriptor++) {
        IMAGE_THUNK_DATA *name_thunk, *address_thunk;
        if (!same_ascii_name((char *)base + descriptor->Name, "user32.dll", 1) || !descriptor->OriginalFirstThunk)
            continue;
        name_thunk = (IMAGE_THUNK_DATA *)(base + descriptor->OriginalFirstThunk);
        address_thunk = (IMAGE_THUNK_DATA *)(base + descriptor->FirstThunk);
        for (; name_thunk->u1.AddressOfData; name_thunk++, address_thunk++) {
            const char *import_name;
            DWORD old;
            if (IMAGE_SNAP_BY_ORDINAL(name_thunk->u1.Ordinal)) continue;
            import_name = (const char *)((IMAGE_IMPORT_BY_NAME *)(base + name_thunk->u1.AddressOfData))->Name;
            for (int i = 0; i < (int)(sizeof(missing) / sizeof(missing[0])); i++) {
                if (!same_ascii_name(import_name, missing[i].name, 0) || GetProcAddress(user32, missing[i].name))
                    continue;   /* a Wine that has the function keeps its own */
                if (VirtualProtect(&address_thunk->u1.Function, sizeof(void *), PAGE_READWRITE, &old)) {
                    address_thunk->u1.Function = (ULONG_PTR)missing[i].replacement;
                    VirtualProtect(&address_thunk->u1.Function, sizeof(void *), old, &old);
                }
            }
        }
    }
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        HANDLE t;
        DisableThreadLibraryCalls(inst);
        resolve_forwarders(inst);
        install();
        /* shortcut: only DesktopMFC.dll is known to import them (Revit 2027); scan all modules if more appear. */
        fill_missing_user32_imports(GetModuleHandleW(L"DesktopMFC.dll"));
        /* urlmon must not be initialised under the loader lock: do it in a thread. */
        t = CreateThread(NULL, 0, install_zone_fix, NULL, 0, NULL);
        if (t) CloseHandle(t);
    }
    return TRUE;
}
