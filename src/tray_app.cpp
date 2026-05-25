#include "tray_app.h"

#include <commctrl.h>
#include <shellapi.h>
#include <algorithm>
#include <cwctype>
#include <memory>
#include <thread>
#include <windowsx.h>

namespace rssh {
namespace {

constexpr UINT WM_TRAY = WM_APP + 1;
constexpr UINT WM_REFRESH_DONE = WM_APP + 2;
constexpr UINT TIMER_REFRESH = 10;
constexpr UINT REFRESH_INTERVAL_MS = 60000;
constexpr UINT ID_REFRESH_BUTTON = 100;
constexpr UINT ID_FIRST_ACTION = 1000;
constexpr UINT ID_CONFIG_EDIT = 2001;
constexpr UINT ID_CONFIG_SAVE = 2002;
constexpr UINT ID_CONFIG_CANCEL = 2003;

struct ConfigEditorState {
    HWND parent = nullptr;
    HWND label = nullptr;
    HWND edit = nullptr;
    HWND save = nullptr;
    HWND cancel = nullptr;
    HFONT font = nullptr;
    std::filesystem::path path;
    std::function<void()> after_save;
};

std::wstring to_edit_newlines(const std::wstring& text) {
    std::wstring out;
    out.reserve(text.size() + 32);
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == L'\n' && (i == 0 || text[i - 1] != L'\r')) out += L'\r';
        out += text[i];
    }
    return out;
}

std::wstring from_edit_newlines(const std::wstring& text) {
    std::wstring out;
    out.reserve(text.size());
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == L'\r') continue;
        out += text[i];
    }
    return out;
}

LRESULT CALLBACK ConfigEditorProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto* state = reinterpret_cast<ConfigEditorState*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_NCCREATE) {
        auto* create = reinterpret_cast<CREATESTRUCTW*>(lp);
        state = reinterpret_cast<ConfigEditorState*>(create->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(state));
        return TRUE;
    }

    if (!state) return DefWindowProcW(hwnd, msg, wp, lp);

    if (msg == WM_CREATE) {
        state->font = CreateFontW(-16, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                  CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, L"Consolas");
        state->label = CreateWindowExW(0, L"STATIC", state->path.wstring().c_str(), WS_CHILD | WS_VISIBLE | SS_LEFT,
                                       18, 14, 640, 22, hwnd, nullptr, GetModuleHandleW(nullptr), nullptr);
        state->edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_VISIBLE | WS_VSCROLL |
                                      ES_LEFT | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN,
                                      18, 44, 640, 360, hwnd, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(ID_CONFIG_EDIT)),
                                      GetModuleHandleW(nullptr), nullptr);
        state->save = CreateWindowExW(0, L"BUTTON", L"Save", WS_CHILD | WS_VISIBLE | BS_DEFPUSHBUTTON,
                                      430, 422, 110, 34, hwnd, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(ID_CONFIG_SAVE)),
                                      GetModuleHandleW(nullptr), nullptr);
        state->cancel = CreateWindowExW(0, L"BUTTON", L"Cancel", WS_CHILD | WS_VISIBLE,
                                        550, 422, 110, 34, hwnd, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(ID_CONFIG_CANCEL)),
                                        GetModuleHandleW(nullptr), nullptr);
        SendMessageW(state->label, WM_SETFONT, reinterpret_cast<WPARAM>(state->font), TRUE);
        SendMessageW(state->edit, WM_SETFONT, reinterpret_cast<WPARAM>(state->font), TRUE);
        SendMessageW(state->save, WM_SETFONT, reinterpret_cast<WPARAM>(state->font), TRUE);
        SendMessageW(state->cancel, WM_SETFONT, reinterpret_cast<WPARAM>(state->font), TRUE);
        std::wstring content = to_edit_newlines(read_text_file(state->path));
        SetWindowTextW(state->edit, content.c_str());
        return 0;
    }

    if (msg == WM_SIZE) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        int margin = 18;
        int button_y = rc.bottom - 52;
        MoveWindow(state->label, margin, 14, rc.right - margin * 2, 22, TRUE);
        MoveWindow(state->edit, margin, 44, rc.right - margin * 2, button_y - 56, TRUE);
        MoveWindow(state->save, rc.right - 246, button_y, 110, 34, TRUE);
        MoveWindow(state->cancel, rc.right - 126, button_y, 110, 34, TRUE);
        return 0;
    }

    if (msg == WM_COMMAND) {
        UINT id = LOWORD(wp);
        if (id == ID_CONFIG_SAVE) {
            int len = GetWindowTextLengthW(state->edit);
            std::wstring text(static_cast<size_t>(len) + 1, L'\0');
            GetWindowTextW(state->edit, text.data(), len + 1);
            text.resize(static_cast<size_t>(len));
            text = from_edit_newlines(text);
            if (!write_text_file_utf8_no_bom(state->path, text)) {
                MessageBoxW(hwnd, L"Failed to save config file.", L"RSSH Config", MB_OK | MB_ICONERROR);
                return 0;
            }
            if (state->after_save) state->after_save();
            DestroyWindow(hwnd);
            return 0;
        }
        if (id == ID_CONFIG_CANCEL) {
            DestroyWindow(hwnd);
            return 0;
        }
    }

    if (msg == WM_CLOSE) {
        DestroyWindow(hwnd);
        return 0;
    }

    if (msg == WM_DESTROY) {
        if (state->font) DeleteObject(state->font);
        delete state;
        return 0;
    }

    return DefWindowProcW(hwnd, msg, wp, lp);
}

} // namespace

TrayApp::TrayApp(HINSTANCE instance, std::wstring title) : instance_(instance), title_(std::move(title)) {
    class_name_ = title_ + L"WindowClass";
}

TrayApp::~TrayApp() {
    remove_tray_icon();
    if (ui_font_) DeleteObject(ui_font_);
    if (header_font_) DeleteObject(header_font_);
}

int TrayApp::run() {
    INITCOMMONCONTROLSEX icc{};
    icc.dwSize = sizeof(icc);
    icc.dwICC = ICC_LISTVIEW_CLASSES | ICC_STANDARD_CLASSES;
    InitCommonControlsEx(&icc);

    create_window();
    if (!hwnd_) {
        DWORD error = GetLastError();
        std::wstring message = L"Failed to create main window. Win32 error: " + std::to_wstring(error);
        MessageBoxW(nullptr, message.c_str(), title_.c_str(), MB_OK | MB_ICONERROR);
        return static_cast<int>(error ? error : 1);
    }
    actions_ = build_actions();
    create_controls();
    add_tray_icon();
    ShowWindow(hwnd_, SW_SHOW);
    LONG_PTR style = GetWindowLongPtrW(hwnd_, GWL_STYLE);
    style |= WS_CAPTION | WS_SYSMENU | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX;
    SetWindowLongPtrW(hwnd_, GWL_STYLE, style);
    SetWindowPos(hwnd_, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    RedrawWindow(hwnd_, nullptr, nullptr, RDW_INVALIDATE | RDW_FRAME | RDW_UPDATENOW);
    UpdateWindow(hwnd_);
    SetTimer(hwnd_, TIMER_REFRESH, REFRESH_INTERVAL_MS, nullptr);
    on_startup();
    refresh();

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return static_cast<int>(msg.wParam);
}

void TrayApp::create_window() {
    WNDCLASSW wc{};
    wc.lpfnWndProc = TrayApp::WndProc;
    wc.hInstance = instance_;
    wc.lpszClassName = class_name_.c_str();
    wc.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    ATOM atom = RegisterClassW(&wc);
    if (!atom && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        return;
    }

    hwnd_ = CreateWindowExW(0, class_name_.c_str(), title_.c_str(), WS_OVERLAPPEDWINDOW,
                            CW_USEDEFAULT, CW_USEDEFAULT, 760, 580, nullptr, nullptr, instance_, this);
    if (hwnd_) SetWindowTextW(hwnd_, title_.c_str());
}

void TrayApp::create_controls() {
    ui_font_ = CreateFontW(-16, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                           CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
    header_font_ = CreateFontW(-30, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                               CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
}

LRESULT CALLBACK TrayApp::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    TrayApp* app = nullptr;
    if (msg == WM_NCCREATE) {
        auto* create = reinterpret_cast<CREATESTRUCTW*>(lp);
        app = reinterpret_cast<TrayApp*>(create->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(app));
        return TRUE;
    } else {
        app = reinterpret_cast<TrayApp*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }

    if (app) return app->handle_message(msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT TrayApp::handle_message(UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_COMMAND) {
        UINT id = LOWORD(wp);
        if (id == ID_REFRESH_BUTTON) {
            refresh();
            return 0;
        }
        for (auto& action : actions_) {
            if (action.id == id) {
                action.callback();
                return 0;
            }
        }
    } else if (msg == WM_TIMER && wp == TIMER_REFRESH) {
        on_timer_tick();
        refresh();
        return 0;
    } else if (msg == WM_SIZE) {
        layout_controls();
        return 0;
    } else if (msg == WM_PAINT) {
        paint();
        return 0;
    } else if (msg == WM_LBUTTONDOWN) {
        POINT point{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        UINT id = hit_test_action(point);
        if (id == ID_REFRESH_BUTTON) {
            refresh();
            return 0;
        }
        for (auto& action : actions_) {
            if (action.id == id) {
                action.callback();
                return 0;
            }
        }
    } else if (msg == WM_REFRESH_DONE) {
        auto* items = reinterpret_cast<std::vector<StatusItem>*>(lp);
        if (items) {
            update_controls(*items);
            delete items;
        }
        refresh_pending_ = false;
        set_status_text(L"Last check complete");
        on_refresh_complete();
        return 0;
    } else if (msg == WM_TRAY) {
        if (lp == WM_RBUTTONUP || lp == WM_CONTEXTMENU) {
            show_tray_menu();
            return 0;
        }
        if (lp == WM_LBUTTONDBLCLK) {
            ShowWindow(hwnd_, SW_RESTORE);
            SetForegroundWindow(hwnd_);
            return 0;
        }
    } else if (msg == WM_CLOSE) {
        ShowWindow(hwnd_, SW_HIDE);
        return 0;
    } else if (msg == WM_SYSCOMMAND && (wp & 0xFFF0) == SC_MINIMIZE) {
        ShowWindow(hwnd_, SW_HIDE);
        return 0;
    } else if (msg == WM_DESTROY) {
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

void TrayApp::refresh() {
    if (refresh_pending_) {
        set_status_text(L"Check already running...");
        return;
    }
    refresh_pending_ = true;
    set_status_text(L"Checking...");
    HWND target = hwnd_;
    std::thread([this, target] {
        auto* items = new std::vector<StatusItem>(collect_status());
        PostMessageW(target, WM_REFRESH_DONE, 0, reinterpret_cast<LPARAM>(items));
    }).detach();
}

void TrayApp::update_controls(const std::vector<StatusItem>& items) {
    current_items_ = items;
    InvalidateRect(hwnd_, nullptr, TRUE);
}

void TrayApp::layout_controls() {
    InvalidateRect(hwnd_, nullptr, TRUE);
}

namespace {

HBRUSH solid(COLORREF color) {
    return CreateSolidBrush(color);
}

void fill_rect(HDC dc, const RECT& rc, COLORREF color) {
    HBRUSH brush = solid(color);
    FillRect(dc, &rc, brush);
    DeleteObject(brush);
}

void round_fill(HDC dc, const RECT& rc, COLORREF fill, COLORREF border, int radius = 14) {
    HBRUSH brush = solid(fill);
    HPEN pen = CreatePen(PS_SOLID, 1, border);
    HGDIOBJ old_brush = SelectObject(dc, brush);
    HGDIOBJ old_pen = SelectObject(dc, pen);
    RoundRect(dc, rc.left, rc.top, rc.right, rc.bottom, radius, radius);
    SelectObject(dc, old_pen);
    SelectObject(dc, old_brush);
    DeleteObject(pen);
    DeleteObject(brush);
}

bool good_value(const std::wstring& value) {
    std::wstring lowered = value;
    std::transform(lowered.begin(), lowered.end(), lowered.begin(), [](wchar_t c) { return static_cast<wchar_t>(towlower(c)); });
    if (lowered.find(L"fail") != std::wstring::npos || lowered.find(L"error") != std::wstring::npos ||
        lowered.find(L"timed out") != std::wstring::npos || lowered.find(L"refused") != std::wstring::npos ||
        lowered.find(L"denied") != std::wstring::npos || lowered.find(L"missing") != std::wstring::npos ||
        lowered.find(L"cannot") != std::wstring::npos || lowered.find(L"curl:") != std::wstring::npos) {
        return false;
    }
    return value == L"OK" || value == L"Running" || value.find(L"OK") != std::wstring::npos ||
           value.find(L"Ready") != std::wstring::npos || value.find(L":\\") != std::wstring::npos ||
           value.find(L".") != std::wstring::npos;
}

std::wstring ellipsize(const std::wstring& value, size_t max_len) {
    if (value.size() <= max_len) return value;
    return value.substr(0, max_len > 1 ? max_len - 1 : max_len) + L"...";
}

} // namespace

void TrayApp::paint() {
    PAINTSTRUCT ps{};
    HDC dc = BeginPaint(hwnd_, &ps);
    RECT client{};
    GetClientRect(hwnd_, &client);

    HDC mem = CreateCompatibleDC(dc);
    HBITMAP bitmap = CreateCompatibleBitmap(dc, client.right - client.left, client.bottom - client.top);
    HGDIOBJ old_bitmap = SelectObject(mem, bitmap);

    fill_rect(mem, client, RGB(245, 247, 250));
    SetBkMode(mem, TRANSPARENT);

    RECT title_rc{28, 22, client.right - 28, 62};
    SelectObject(mem, header_font_);
    SetTextColor(mem, RGB(20, 28, 38));
    DrawTextW(mem, title_.c_str(), -1, &title_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    RECT sub_rc{30, 62, client.right - 250, 90};
    SelectObject(mem, ui_font_);
    SetTextColor(mem, RGB(91, 103, 116));
    DrawTextW(mem, L"Live status and controls for the RSSH node", -1, &sub_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    int ok_count = 0;
    int fail_count = 0;
    for (const auto& item : current_items_) {
        if (good_value(item.value)) ++ok_count;
        else ++fail_count;
    }

    RECT summary{client.right - 230, 58, client.right - 28, 100};
    round_fill(mem, summary, fail_count == 0 ? RGB(232, 247, 238) : RGB(255, 240, 235),
               fail_count == 0 ? RGB(174, 222, 190) : RGB(237, 176, 160), 18);
    std::wstring summary_text = std::to_wstring(ok_count) + L" OK / " + std::to_wstring(fail_count) + L" issues";
    RECT summary_text_rc{summary.left + 16, summary.top, summary.right - 16, summary.bottom};
    SetTextColor(mem, fail_count == 0 ? RGB(23, 114, 69) : RGB(170, 70, 48));
    DrawTextW(mem, summary_text.c_str(), -1, &summary_text_rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    RECT panel{24, 124, client.right - 24, client.bottom - 154};
    round_fill(mem, panel, RGB(255, 255, 255), RGB(222, 228, 235), 18);

    RECT header{panel.left + 18, panel.top + 12, panel.right - 18, panel.top + 42};
    SetTextColor(mem, RGB(91, 103, 116));
    DrawTextW(mem, L"CHECK", -1, &header, DT_LEFT | DT_VCENTER | DT_SINGLELINE);
    RECT result_header{panel.left + 250, panel.top + 12, panel.right - 18, panel.top + 42};
    DrawTextW(mem, L"RESULT", -1, &result_header, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    int row_top = panel.top + 48;
    int row_height = 34;
    for (const auto& item : current_items_) {
        if (row_top + row_height > panel.bottom - 8) break;
        RECT row{panel.left + 10, row_top, panel.right - 10, row_top + row_height};
        fill_rect(mem, row, RGB(255, 255, 255));

        RECT name_rc{row.left + 10, row.top, panel.left + 235, row.bottom};
        SetTextColor(mem, RGB(30, 41, 55));
        DrawTextW(mem, item.name.c_str(), -1, &name_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

        bool ok = good_value(item.value);
        RECT pill{panel.left + 250, row.top + 6, panel.left + 328, row.bottom - 6};
        if (item.value == L"OK" || item.value == L"FAIL" || item.value == L"Running" || item.value == L"Ready") {
            round_fill(mem, pill, ok ? RGB(224, 247, 233) : RGB(255, 231, 225),
                       ok ? RGB(184, 226, 199) : RGB(240, 185, 171), 14);
            SetTextColor(mem, ok ? RGB(23, 114, 69) : RGB(178, 65, 42));
            DrawTextW(mem, item.value.c_str(), -1, &pill, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
        } else {
            RECT value_rc{panel.left + 250, row.top, panel.right - 18, row.bottom};
            std::wstring value = ellipsize(item.value, 78);
            SetTextColor(mem, RGB(51, 65, 85));
            DrawTextW(mem, value.c_str(), -1, &value_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
        }

        HPEN line = CreatePen(PS_SOLID, 1, RGB(238, 242, 246));
        HGDIOBJ old_pen = SelectObject(mem, line);
        MoveToEx(mem, panel.left + 18, row.bottom, nullptr);
        LineTo(mem, panel.right - 18, row.bottom);
        SelectObject(mem, old_pen);
        DeleteObject(line);

        row_top += row_height;
    }

    std::vector<std::pair<UINT, std::wstring>> buttons{{ID_REFRESH_BUTTON, L"Refresh"}};
    for (const auto& action : actions_) buttons.push_back({action.id, action.label});

    int row_count = 1;
    int probe_x = 24;
    for (const auto& button : buttons) {
        int width = button.second.size() > 14 ? 155 : 130;
        if (probe_x + width > client.right - 24) {
            ++row_count;
            probe_x = 24;
        }
        probe_x += width + 10;
    }

    action_rects_.clear();
    int x = 24;
    int y = client.bottom - 44 - (row_count * 44);
    auto draw_button = [&](UINT id, const std::wstring& label, int width) {
        if (x + width > client.right - 24) {
            x = 24;
            y += 44;
        }
        RECT rc{x, y, x + width, y + 36};
        round_fill(mem, rc, RGB(28, 100, 242), RGB(28, 100, 242), 14);
        SetTextColor(mem, RGB(255, 255, 255));
        DrawTextW(mem, label.c_str(), -1, &rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
        action_rects_.push_back({id, rc});
        x += width + 10;
    };

    for (const auto& button : buttons) {
        draw_button(button.first, button.second, button.second.size() > 14 ? 155 : 130);
    }

    RECT footer{24, client.bottom - 32, client.right - 24, client.bottom - 8};
    SetTextColor(mem, RGB(91, 103, 116));
    DrawTextW(mem, status_text_.c_str(), -1, &footer, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

    BitBlt(dc, 0, 0, client.right - client.left, client.bottom - client.top, mem, 0, 0, SRCCOPY);
    SelectObject(mem, old_bitmap);
    DeleteObject(bitmap);
    DeleteDC(mem);
    EndPaint(hwnd_, &ps);
}

UINT TrayApp::hit_test_action(POINT point) const {
    for (const auto& [id, rc] : action_rects_) {
        if (PtInRect(&rc, point)) return id;
    }
    return 0;
}

void TrayApp::set_status_text(const std::wstring& text) {
    status_text_ = text;
    if (hwnd_) InvalidateRect(hwnd_, nullptr, FALSE);
}

void TrayApp::show_message(const std::wstring& title, const std::wstring& body) {
    MessageBoxW(hwnd_, body.c_str(), title.c_str(), MB_OK | MB_ICONINFORMATION);
}

bool TrayApp::confirm(const std::wstring& title, const std::wstring& body) {
    return MessageBoxW(hwnd_, body.c_str(), title.c_str(), MB_YESNO | MB_ICONQUESTION) == IDYES;
}

void TrayApp::edit_config_file(const std::filesystem::path& path, std::function<void()> after_save) {
    static bool registered = false;
    if (!registered) {
        WNDCLASSW wc{};
        wc.lpfnWndProc = ConfigEditorProc;
        wc.hInstance = instance_;
        wc.lpszClassName = L"RSSHConfigEditorWindowClass";
        wc.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
        wc.hCursor = LoadCursorW(nullptr, IDC_IBEAM);
        wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
        RegisterClassW(&wc);
        registered = true;
    }

    auto* state = new ConfigEditorState;
    state->parent = hwnd_;
    state->path = path;
    state->after_save = std::move(after_save);

    std::wstring title = L"Edit config - " + path.wstring();
    HWND editor = CreateWindowExW(WS_EX_DLGMODALFRAME, L"RSSHConfigEditorWindowClass", title.c_str(),
                                  WS_OVERLAPPEDWINDOW | WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT,
                                  720, 520, hwnd_, nullptr, instance_, state);
    if (!editor) {
        delete state;
        show_message(L"RSSH Config", L"Failed to open config editor.");
        return;
    }
    SetForegroundWindow(editor);
}

void TrayApp::add_tray_icon() {
    nid_.cbSize = sizeof(nid_);
    nid_.hWnd = hwnd_;
    nid_.uID = 1;
    nid_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    nid_.uCallbackMessage = WM_TRAY;
    nid_.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    wcsncpy_s(nid_.szTip, title_.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_ADD, &nid_);
}

void TrayApp::remove_tray_icon() {
    if (nid_.hWnd) Shell_NotifyIconW(NIM_DELETE, &nid_);
    nid_.hWnd = nullptr;
}

void TrayApp::show_tray_menu() {
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, ID_REFRESH_BUTTON, L"Refresh");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    for (auto& action : actions_) {
        AppendMenuW(menu, MF_STRING, action.id, action.label.c_str());
    }
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_FIRST_ACTION + 999, L"Exit");

    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(hwnd_);
    UINT chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd_, nullptr);
    DestroyMenu(menu);

    if (chosen == ID_REFRESH_BUTTON) {
        refresh();
    } else if (chosen == ID_FIRST_ACTION + 999) {
        DestroyWindow(hwnd_);
    } else {
        for (auto& action : actions_) {
            if (action.id == chosen) {
                action.callback();
                break;
            }
        }
    }
}

} // namespace rssh
