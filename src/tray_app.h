#pragma once

#include "common.h"

#include <shellapi.h>

#include <filesystem>
#include <functional>
#include <string>
#include <vector>

namespace rssh {

struct StatusItem {
    std::wstring name;
    std::wstring value;
};

struct MenuAction {
    UINT id;
    std::wstring label;
    std::function<void()> callback;
};

class TrayApp {
public:
    TrayApp(HINSTANCE instance, std::wstring title);
    virtual ~TrayApp();

    int run();

protected:
    virtual std::vector<StatusItem> collect_status() = 0;
    virtual std::vector<MenuAction> build_actions() = 0;
    virtual void on_startup() {}
    virtual void on_timer_tick() {}
    virtual void on_refresh_complete() {}

    void refresh();
    void set_status_text(const std::wstring& text);
    void show_message(const std::wstring& title, const std::wstring& body);
    bool confirm(const std::wstring& title, const std::wstring& body);
    void edit_config_file(const std::filesystem::path& path, std::function<void()> after_save);
    HWND hwnd() const { return hwnd_; }

private:
    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
    LRESULT handle_message(UINT msg, WPARAM wp, LPARAM lp);
    void create_window();
    void create_controls();
    void update_controls(const std::vector<StatusItem>& items);
    void layout_controls();
    void paint();
    UINT hit_test_action(POINT point) const;
    void add_tray_icon();
    void remove_tray_icon();
    void show_tray_menu();

    HINSTANCE instance_;
    HWND hwnd_ = nullptr;
    std::wstring title_;
    std::wstring class_name_;
    NOTIFYICONDATAW nid_{};
    HFONT ui_font_ = nullptr;
    HFONT header_font_ = nullptr;
    std::vector<MenuAction> actions_;
    std::vector<StatusItem> current_items_;
    std::vector<std::pair<UINT, RECT>> action_rects_;
    std::wstring status_text_ = L"Starting...";
    bool refresh_pending_ = false;
};

} // namespace rssh
