#include "tray_app.h"

#include <filesystem>

using namespace std::chrono_literals;
namespace fs = std::filesystem;

namespace {

class ManualPc1App final : public rssh::TrayApp {
public:
    explicit ManualPc1App(HINSTANCE instance)
        : TrayApp(instance, L"RSSH Manual PC1"),
          paths_(rssh::discover_paths()),
          config_(rssh::load_ini(config_path())) {}

private:
    void on_startup() override {
        ensure_config_file();
        config_ = rssh::load_ini(config_path());
    }

    std::vector<rssh::StatusItem> collect_status() override {
        std::wstring host = pc2_host();
        int ssh_port = pc2_ssh_port();
        int xray_public_port = public_port();
        int reverse_port = tunnel_port();
        std::wstring socks_host = pc1_socks_host();
        int socks_port = pc1_socks_port();

        return {
            {L"Repo root", paths_.repo_root.wstring()},
            {L"PC1 v2rayN SOCKS", rssh::status_from_bool(rssh::tcp_connect(socks_host, socks_port, 2s))},
            {L"PC2 SSH " + host + L":" + std::to_wstring(ssh_port), rssh::status_from_bool(rssh::tcp_connect(host, ssh_port, 4s))},
            {L"Manual SSH tunnel", rssh::status_from_bool(is_tunnel_running())},
            {L"PC2 personal Xray", remote_service_status()},
            {L"PC2 public port " + std::to_wstring(xray_public_port), remote_listener_status(xray_public_port, false)},
            {L"PC2 tunnel SOCKS " + std::to_wstring(reverse_port), remote_listener_status(reverse_port, true)},
            {L"PC2 tunnel egress", remote_tunnel_egress()},
            {L"Personal link", client_link_summary()},
        };
    }

    std::vector<rssh::MenuAction> build_actions() override {
        return {
            {1001, L"Open tunnel", [this] { open_tunnel(); }},
            {1002, L"Close tunnel", [this] { close_tunnel(); }},
            {1003, L"Test status", [this] { refresh(); }},
            {1004, L"Copy personal link", [this] { copy_link(); }},
            {1005, L"Run PC2 setup", [this] { run_pc2_setup(); }},
            {1006, L"Open logs", [this] { rssh::open_path(paths_.repo_root / L"logs"); }},
            {1007, L"Edit config", [this] { edit_config(); }},
        };
    }

    fs::path config_path() const {
        return paths_.repo_root / L"config" / L"manual-pc1.ini";
    }

    void ensure_config_file() {
        fs::path path = config_path();
        if (fs::exists(path) && !rssh::trim(rssh::read_text_file(path)).empty()) return;
        fs::create_directories(path.parent_path());
        rssh::write_text_file_utf8_no_bom(
            path,
            L"[pc1]\n"
            L"pc1_socks_host=127.0.0.1\n"
            L"pc1_socks_port=10808\n"
            L"pc2_tunnel_port=33080\n"
            L"auto_close_minutes=0\n\n"
            L"[pc2]\n"
            L"host=PC2_PUBLIC_IP_OR_HOST\n"
            L"user=root\n"
            L"ssh_port=9011\n"
            L"public_port=9444\n"
            L"identity_file=%USERPROFILE%\\.ssh\\pc1_manual_to_pc2_ed25519\n\n"
            L"[paths]\n"
            L"log_file=logs\\manual-tunnel.log\n"
            L"client_link=config\\manual-v2rayng-link.txt\n");
    }

    std::wstring pc2_host() const { return config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST"); }
    std::wstring pc2_user() const { return config_.get(L"pc2", L"user", L"root"); }
    int pc2_ssh_port() const { return config_.get_int(L"pc2", L"ssh_port", 9011); }
    int public_port() const { return config_.get_int(L"pc2", L"public_port", 9444); }
    int tunnel_port() const { return config_.get_int(L"pc1", L"pc2_tunnel_port", 33080); }
    std::wstring pc1_socks_host() const { return config_.get(L"pc1", L"pc1_socks_host", L"127.0.0.1"); }
    int pc1_socks_port() const { return config_.get_int(L"pc1", L"pc1_socks_port", 10808); }
    fs::path identity_file() const { return rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file", L"%USERPROFILE%\\.ssh\\pc1_manual_to_pc2_ed25519")); }
    fs::path log_file() const { return paths_.repo_root / config_.get(L"paths", L"log_file", L"logs\\manual-tunnel.log"); }
    fs::path link_file() const { return paths_.repo_root / config_.get(L"paths", L"client_link", L"config\\manual-v2rayng-link.txt"); }

    std::wstring ssh_prefix() const {
        return L"ssh.exe -i " + rssh::quote_arg(identity_file().wstring()) +
               L" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=6 -p " +
               std::to_wstring(pc2_ssh_port()) + L" " + pc2_user() + L"@" + pc2_host();
    }

    bool is_tunnel_running() const {
        std::wstring reverse = L"*-R 127.0.0.1:" + std::to_wstring(tunnel_port()) + L":" +
                               pc1_socks_host() + L":" + std::to_wstring(pc1_socks_port()) + L"*";
        std::wstring script =
            L"Get-CimInstance Win32_Process | ? { $_.Name -like 'ssh*' -and $_.CommandLine -like " +
            rssh::ps_single_quote(reverse) + L" } | Select-Object -First 1 | % { 'OK' }";
        auto result = rssh::run_capture(rssh::powershell_command(script), 8s);
        return result.output.find(L"OK") != std::wstring::npos;
    }

    std::wstring remote_service_status() const {
        auto result = rssh::run_capture(ssh_prefix() + L" \"systemctl is-active personal-edge-xray.service 2>/dev/null || true\"", 12s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring remote_listener_status(int port, bool local_only) const {
        std::wstring grep = local_only ? L"127.0.0.1:" : L":";
        auto result = rssh::run_capture(ssh_prefix() + L" \"sh -lc 'ss -lnt 2>/dev/null | grep -q " +
                                            grep + std::to_wstring(port) + L" && echo OK || echo closed'\"",
                                        12s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring remote_tunnel_egress() const {
        auto result = rssh::run_capture(ssh_prefix() + L" \"curl -sS --proxy socks5h://127.0.0.1:" +
                                            std::to_wstring(tunnel_port()) +
                                            L" --max-time 8 https://ifconfig.me\"",
                                        18s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring client_link_summary() const {
        fs::path path = link_file();
        if (!fs::exists(path)) return L"Missing";
        std::wstring text = rssh::trim(rssh::read_text_file(path));
        if (text.empty()) return L"Empty";
        return text.size() > 70 ? text.substr(0, 70) + L"..." : text;
    }

    void open_tunnel() {
        fs::path script = paths_.repo_root / L"pc1" / L"Open-ManualTunnel.ps1";
        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " +
                               rssh::quote_arg(script.wstring()) + L" -Pc2Host " + rssh::quote_arg(pc2_host()) +
                               L" -Pc2User " + rssh::quote_arg(pc2_user()) + L" -Pc2SshPort " + std::to_wstring(pc2_ssh_port()) +
                               L" -IdentityFile " + rssh::quote_arg(identity_file().wstring()) +
                               L" -Pc1SocksHost " + rssh::quote_arg(pc1_socks_host()) +
                               L" -Pc1SocksPort " + std::to_wstring(pc1_socks_port()) +
                               L" -Pc2TunnelPort " + std::to_wstring(tunnel_port()) +
                               L" -PublicPort " + std::to_wstring(public_port()) +
                               L" -LogFile " + rssh::quote_arg(log_file().wstring());
        bool ok = rssh::run_detached(command, paths_.repo_root);
        show_message(L"RSSH Manual PC1", ok ? L"Manual tunnel open requested." : L"Failed to request manual tunnel open.");
        refresh();
    }

    void close_tunnel() {
        fs::path script = paths_.repo_root / L"pc1" / L"Close-ManualTunnel.ps1";
        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " +
                               rssh::quote_arg(script.wstring()) + L" -Pc2Host " + rssh::quote_arg(pc2_host()) +
                               L" -Pc2User " + rssh::quote_arg(pc2_user()) + L" -Pc2SshPort " + std::to_wstring(pc2_ssh_port()) +
                               L" -IdentityFile " + rssh::quote_arg(identity_file().wstring()) +
                               L" -Pc1SocksHost " + rssh::quote_arg(pc1_socks_host()) +
                               L" -Pc1SocksPort " + std::to_wstring(pc1_socks_port()) +
                               L" -Pc2TunnelPort " + std::to_wstring(tunnel_port()) +
                               L" -LogFile " + rssh::quote_arg(log_file().wstring());
        bool ok = rssh::run_detached(command, paths_.repo_root);
        show_message(L"RSSH Manual PC1", ok ? L"Manual tunnel close requested." : L"Failed to request manual tunnel close.");
        refresh();
    }

    void run_pc2_setup() {
        fs::path script = paths_.repo_root / L"pc1" / L"Setup-ManualPc2.ps1";
        std::wstring args = L"-NoProfile -ExecutionPolicy Bypass -NoExit -File " + rssh::quote_arg(script.wstring()) +
                            L" -Pc2Host " + rssh::quote_arg(pc2_host()) +
                            L" -Pc2User " + rssh::quote_arg(pc2_user()) +
                            L" -Pc2SshPort " + std::to_wstring(pc2_ssh_port()) +
                            L" -IdentityFile " + rssh::quote_arg(identity_file().wstring()) +
                            L" -PublicPort " + std::to_wstring(public_port()) +
                            L" -TunnelPort " + std::to_wstring(tunnel_port());
        ShellExecuteW(hwnd(), L"open", L"powershell.exe", args.c_str(), paths_.repo_root.wstring().c_str(), SW_SHOWNORMAL);
    }

    void copy_link() {
        fs::path path = link_file();
        if (!fs::exists(path)) {
            show_message(L"RSSH Manual PC1", L"Personal link file is missing. Run PC2 setup first.");
            return;
        }
        std::wstring link = rssh::trim(rssh::read_text_file(path));
        if (link.empty()) {
            show_message(L"RSSH Manual PC1", L"Personal link file is empty.");
            return;
        }
        if (rssh::copy_to_clipboard(hwnd(), link)) {
            show_message(L"RSSH Manual PC1", L"Personal v2rayNG link copied.");
        }
    }

    void edit_config() {
        fs::path path = config_path();
        edit_config_file(path, [this, path] {
            config_ = rssh::load_ini(path);
            refresh();
        });
    }

    rssh::Paths paths_;
    rssh::IniConfig config_;
};

} // namespace

int APIENTRY wWinMain(HINSTANCE instance, HINSTANCE, LPWSTR, int) {
    ManualPc1App app(instance);
    return app.run();
}

