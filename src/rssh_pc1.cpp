#include "tray_app.h"

#include <atomic>
#include <filesystem>
#include <thread>

using namespace std::chrono_literals;
namespace fs = std::filesystem;

namespace {

class Pc1App final : public rssh::TrayApp {
public:
    explicit Pc1App(HINSTANCE instance)
        : TrayApp(instance, L"RSSH PC1"),
          paths_(rssh::discover_paths()),
          config_(rssh::load_ini(paths_.repo_root / L"config" / L"pc1.ini")) {}

private:
    void on_refresh_complete() override {
        ensure_tunnel_running();
    }

    void on_timer_tick() override {
        ensure_tunnel_running();
    }

    void ensure_tunnel_running() {
        if (watchdog_check_running_.exchange(true)) return;
        struct Guard {
            std::atomic_bool& flag;
            ~Guard() { flag = false; }
        } guard{watchdog_check_running_};

        if (!config_.get_int(L"pc1", L"auto_restart_tunnel", 1)) return;

        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        std::wstring pc2_host = config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST");
        int pc2_ssh_port = config_.get_int(L"pc2", L"ssh_port", 9011);
        if (!rssh::tcp_connect(L"127.0.0.1", pc1_socks_port, 2s)) return;
        if (!rssh::tcp_connect(pc2_host, pc2_ssh_port, 4s)) return;
        if (is_tunnel_running()) return;

        start_tunnel(false, false);
        set_status_text(L"Reverse tunnel was down; restart requested.");
    }

    void on_startup() override {
        ensure_config_file();
        config_ = rssh::load_ini(config_path());

        bool opened_config = false;
        if (needs_config_prompt()) {
            show_message(L"RSSH PC1 first setup",
                         L"PC1 needs PC2 connection settings before it can start the reverse tunnel.\n\n"
                         L"Fill host, user, ssh_port, and identity_file, then Save.");
            edit_config();
            opened_config = true;
        }

        fs::path identity = rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file"));
        if (!identity.empty() && !fs::exists(identity) &&
            confirm(L"RSSH PC1 first setup",
                    L"The SSH private key does not exist:\n" + identity.wstring() +
                        L"\n\nGenerate a new PC1 SSH key pair now?")) {
            generate_ssh_key(identity);
        }

        fs::path public_key = identity;
        public_key += L".pub";
        if (!opened_config && !identity.empty() && fs::exists(public_key) && !fs::exists(first_run_marker())) {
            show_message(L"RSSH PC1 first setup",
                         L"PC1 public key is ready.\n\nCopy this public key to PC2 when the PC2 app asks for it:\n" +
                             public_key.wstring());
            mark_first_run_seen();
        }

        start_watchdog_process();
        start_watchdog_thread();
    }

    void start_watchdog_process() {
        if (!config_.get_int(L"pc1", L"auto_restart_tunnel", 1)) return;

        std::wstring host = config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST");
        std::wstring user = config_.get(L"pc2", L"user", L"root");
        int ssh_port = config_.get_int(L"pc2", L"ssh_port", 9011);
        if (is_watchdog_running(host, ssh_port)) return;
        stop_stale_watchdogs(host, ssh_port);
        std::wstring pc1_socks_host = config_.get(L"pc1", L"pc1_socks_host", L"127.0.0.1");
        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        int pc2_tunnel_port = config_.get_int(L"pc1", L"pc2_tunnel_port", 31080);
        std::wstring ssh_proxy_enabled = config_.get(L"pc1", L"ssh_proxy_enabled", L"0");
        std::wstring ssh_proxy_host = config_.get(L"pc1", L"ssh_proxy_host", L"");
        int ssh_proxy_port = config_.get_int(L"pc1", L"ssh_proxy_port", 0);
        fs::path identity = rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file"));
        fs::path script = paths_.repo_root / L"pc1" / L"Watch-ReverseTunnel.ps1";
        fs::path log = paths_.repo_root / L"logs" / L"reverse-tunnel-watchdog.log";

        if (!fs::exists(script)) return;

        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " +
                               rssh::quote_arg(script.wstring()) + L" -Pc2Host " + rssh::quote_arg(host) +
                               L" -Pc2User " + rssh::quote_arg(user) + L" -Pc2SshPort " + std::to_wstring(ssh_port) +
                               L" -Pc1SocksHost " + rssh::quote_arg(pc1_socks_host) +
                               L" -Pc1SocksPort " + std::to_wstring(pc1_socks_port) +
                               L" -Pc2TunnelPort " + std::to_wstring(pc2_tunnel_port) +
                               L" -IdentityFile " + rssh::quote_arg(identity.wstring()) +
                               L" -LogFile " + rssh::quote_arg(log.wstring());
        if ((ssh_proxy_enabled == L"1" || ssh_proxy_enabled == L"true") && !ssh_proxy_host.empty() && ssh_proxy_port > 0) {
            command += L" -SocksProxyHost " + rssh::quote_arg(ssh_proxy_host) + L" -SocksProxyPort " + std::to_wstring(ssh_proxy_port);
        }
        rssh::run_detached(command, paths_.repo_root);
    }

    bool is_watchdog_running(const std::wstring& host, int ssh_port) {
        std::wstring script =
            L"$p=Get-CimInstance Win32_Process | ? { "
            L"$_.Name -like 'powershell*' -and $_.CommandLine -like '*-File*Watch-ReverseTunnel.ps1*' "
            L"-and $_.CommandLine -like '*-Pc2Host " + host + L"*' "
            L"-and $_.CommandLine -like '*-Pc2SshPort " + std::to_wstring(ssh_port) + L"*' "
            L"-and $_.CommandLine -notlike '*Get-CimInstance*' }; if($p){'OK'}";
        auto result = rssh::run_capture(rssh::powershell_command(script), 8s);
        return result.output.find(L"OK") != std::wstring::npos;
    }

    void stop_stale_watchdogs(const std::wstring& host, int ssh_port) {
        std::wstring script =
            L"$hostArg=" + rssh::ps_single_quote(host) + L"; $portArg='-Pc2SshPort " + std::to_wstring(ssh_port) + L"'; "
            L"Get-CimInstance Win32_Process | ? { "
            L"$_.Name -like 'powershell*' -and $_.CommandLine -like '*-File*Watch-ReverseTunnel.ps1*' "
            L"-and $_.CommandLine -notlike '*Get-CimInstance*' "
            L"-and ($_.CommandLine -notlike ('*-Pc2Host ' + $hostArg + '*') -or $_.CommandLine -notlike ('*' + $portArg + '*')) "
            L"} | % { Stop-Process -Id $_.ProcessId -Force }";
        rssh::run_capture(rssh::powershell_command(script), 8s);
    }

    void start_watchdog_thread() {
        if (watchdog_started_.exchange(true)) return;
        std::thread([this] {
            while (IsWindow(hwnd())) {
                std::this_thread::sleep_for(15s);
                if (!IsWindow(hwnd())) break;
                ensure_tunnel_running();
            }
        }).detach();
    }

    std::vector<rssh::StatusItem> collect_status() override {
        std::vector<rssh::StatusItem> items;
        std::wstring pc2_host = config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST");
        int pc2_ssh_port = config_.get_int(L"pc2", L"ssh_port", 9011);
        std::wstring pc1_socks_host = config_.get(L"pc1", L"pc1_socks_host", L"127.0.0.1");
        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        int pc2_tunnel_port = config_.get_int(L"pc1", L"pc2_tunnel_port", 31080);

        items.push_back({L"Repo root", paths_.repo_root.wstring()});
        items.push_back({L"Auto restart tunnel", config_.get_int(L"pc1", L"auto_restart_tunnel", 1) ? L"OK" : L"Disabled"});
        items.push_back({L"pc1 upstream SOCKS", rssh::status_from_bool(rssh::tcp_connect(pc1_socks_host, pc1_socks_port, 2s))});
        items.push_back({L"pc2 SSH " + pc2_host + L":" + std::to_wstring(pc2_ssh_port),
                         rssh::status_from_bool(rssh::tcp_connect(pc2_host, pc2_ssh_port, 4s))});
        items.push_back({L"Reverse tunnel process", rssh::status_from_bool(is_tunnel_running())});
        items.push_back({L"Config health monitor", rssh::status_from_bool(is_config_health_monitor_running())});
        items.push_back({L"pc2 tunnel SOCKS", remote_tunnel_status(pc2_tunnel_port)});
        items.push_back({L"pc1 egress IP", local_egress_ip(pc1_socks_host, pc1_socks_port)});
        return items;
    }

    std::vector<rssh::MenuAction> build_actions() override {
        return {
            {1001, L"Start/restart tunnel", [this] { start_tunnel(true, true); }},
            {1002, L"Stop tunnel", [this] { stop_tunnel(); }},
            {1003, L"Test all", [this] { refresh(); }},
            {1008, L"Start config health monitor", [this] { start_config_health_monitor(true); }},
            {1009, L"Stop config health monitor", [this] { stop_config_health_monitor(true); }},
            {1010, L"Run config optimizer now", [this] { run_config_optimizer(false); }},
            {1011, L"Open optimizer results", [this] { open_optimizer_results(); }},
            {1005, L"Open logs", [this] { rssh::open_path(paths_.repo_root / L"logs"); }},
            {1006, L"Edit config", [this] { edit_config(); }},
            {1007, L"Copy PC1 public key", [this] { copy_public_key(); }},
        };
    }

    fs::path config_path() const {
        return paths_.repo_root / L"config" / L"pc1.ini";
    }

    fs::path first_run_marker() const {
        return paths_.repo_root / L"logs" / L"pc1-first-run-complete.marker";
    }

    void mark_first_run_seen() const {
        fs::create_directories(first_run_marker().parent_path());
        rssh::write_text_file_utf8_no_bom(first_run_marker(), L"ok\n");
    }

    void ensure_config_file() {
        fs::path path = config_path();
        if (fs::exists(path) && !rssh::trim(rssh::read_text_file(path)).empty()) return;

        fs::create_directories(path.parent_path());
        std::wstring template_ini =
            L"[pc1]\n"
            L"pc1_socks_host=127.0.0.1\n"
            L"pc1_socks_port=10808\n"
            L"upstream_profile=v2rayn\n"
            L"warp_socks_host=127.0.0.1\n"
            L"warp_socks_port=40000\n"
            L"ssh_proxy_enabled=0\n"
            L"ssh_proxy_host=127.0.0.1\n"
            L"ssh_proxy_port=40000\n"
            L"auto_restart_tunnel=1\n"
            L"tunnel_bind_host=127.0.0.1\n"
            L"pc2_tunnel_port=31080\n"
            L"\n"
            L"[pc2]\n"
            L"host=PC2_PUBLIC_IP_OR_HOST\n"
            L"user=root\n"
            L"ssh_port=9011\n"
            L"identity_file=%USERPROFILE%\\.ssh\\pc1_to_pc2_rssh_ed25519\n"
            L"\n"
            L"[paths]\n"
            L"repo_root=\n"
            L"startup_launcher=%APPDATA%\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\PC1 Reverse SSH Tunnel To PC2.cmd\n"
            L"log_file=logs\\reverse-tunnel-ui.log\n"
            L"client_link=dist\\pc2-usb-bundle\\generated\\v2rayng-links.txt\n";
        rssh::write_text_file_utf8_no_bom(path, template_ini);
    }

    bool needs_config_prompt() const {
        std::wstring host = config_.get(L"pc2", L"host");
        std::wstring user = config_.get(L"pc2", L"user");
        std::wstring identity = config_.get(L"pc2", L"identity_file");
        return host.empty() || user.empty() || identity.empty() ||
               host == L"PC2_PUBLIC_IP_OR_HOST" || user == L"PC2_WINDOWS_USER";
    }

    bool is_tunnel_running() {
        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        int pc2_tunnel_port = config_.get_int(L"pc1", L"pc2_tunnel_port", 31080);
        std::wstring reverse = L"*-R 127.0.0.1:" + std::to_wstring(pc2_tunnel_port) +
                               L":127.0.0.1:" + std::to_wstring(pc1_socks_port) + L"*";
        std::wstring script =
            L"$p=Get-CimInstance Win32_Process | ? { "
            L"$_.Name -like 'ssh*' -and $_.CommandLine -like '* -N *' -and "
            L"$_.CommandLine -like " + rssh::ps_single_quote(reverse) + L" }; if($p){'OK'}";
        auto result = rssh::run_capture(rssh::powershell_command(script), 8s);
        return result.output.find(L"OK") != std::wstring::npos;
    }

    std::wstring local_egress_ip(const std::wstring& socks_host, int socks_port) {
        std::wstring command = L"curl.exe -sS --proxy socks5h://" + socks_host + L":" + std::to_wstring(socks_port) +
                               L" --ssl-no-revoke --max-time 8 https://ifconfig.me";
        auto result = rssh::run_capture(command, 10s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring remote_tunnel_status(int tunnel_port) {
        std::wstring host = config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST");
        std::wstring user = config_.get(L"pc2", L"user", L"root");
        int ssh_port = config_.get_int(L"pc2", L"ssh_port", 9011);
        fs::path identity = rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file"));
        std::wstring ssh_prefix = L"ssh.exe -i " + rssh::quote_arg(identity.wstring()) +
                                  L" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -p " + std::to_wstring(ssh_port) + L" " +
                                  user + L"@" + host;
        std::wstring command = ssh_prefix +
                               L" \"sh -lc 'curl -sS --proxy socks5h://127.0.0.1:" + std::to_wstring(tunnel_port) +
                               L" --max-time 8 https://ifconfig.me'\"";
        auto result = rssh::run_capture(command, 30s);
        auto line = rssh::first_nonempty_line(result.output);
        if (result.exit_code == 0 && !line.empty()) return line;

        std::wstring listener_command = ssh_prefix + L" \"sh -lc 'ss -lnt 2>/dev/null | grep 127.0.0.1:" +
                                        std::to_wstring(tunnel_port) + L" || netstat -lnt 2>/dev/null | grep 127.0.0.1:" +
                                        std::to_wstring(tunnel_port) + L"'\"";
        auto listener = rssh::run_capture(listener_command, 25s);
        return listener.exit_code == 0 && !rssh::first_nonempty_line(listener.output).empty() ? L"OK" : L"FAIL";
    }

    void start_tunnel(bool notify, bool do_refresh) {
        stop_tunnel();
        std::wstring host = config_.get(L"pc2", L"host", L"PC2_PUBLIC_IP_OR_HOST");
        std::wstring user = config_.get(L"pc2", L"user", L"root");
        int ssh_port = config_.get_int(L"pc2", L"ssh_port", 9011);
        std::wstring pc1_socks_host = config_.get(L"pc1", L"pc1_socks_host", L"127.0.0.1");
        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        int pc2_tunnel_port = config_.get_int(L"pc1", L"pc2_tunnel_port", 31080);
        std::wstring ssh_proxy_enabled = config_.get(L"pc1", L"ssh_proxy_enabled", L"0");
        std::wstring ssh_proxy_host = config_.get(L"pc1", L"ssh_proxy_host", L"");
        int ssh_proxy_port = config_.get_int(L"pc1", L"ssh_proxy_port", 0);
        fs::path identity = rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file"));
        fs::path script = paths_.repo_root / L"pc1" / L"Start-ReverseTunnel.ps1";
        fs::path log = paths_.repo_root / config_.get(L"paths", L"log_file", L"logs\\reverse-tunnel-ui.log");

        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " +
                               rssh::quote_arg(script.wstring()) + L" -Pc2Host " + rssh::quote_arg(host) +
                               L" -Pc2User " + rssh::quote_arg(user) + L" -Pc2SshPort " + std::to_wstring(ssh_port) +
                               L" -Pc1SocksHost " + rssh::quote_arg(pc1_socks_host) +
                               L" -Pc1SocksPort " + std::to_wstring(pc1_socks_port) +
                               L" -Pc2TunnelPort " + std::to_wstring(pc2_tunnel_port) +
                               L" -IdentityFile " + rssh::quote_arg(identity.wstring());
        if ((ssh_proxy_enabled == L"1" || ssh_proxy_enabled == L"true") && !ssh_proxy_host.empty() && ssh_proxy_port > 0) {
            command += L" -SocksProxyHost " + rssh::quote_arg(ssh_proxy_host) + L" -SocksProxyPort " + std::to_wstring(ssh_proxy_port);
        }
        command += L" *> " + rssh::quote_arg(log.wstring());
        bool started = rssh::run_detached(command, paths_.repo_root);
        if (notify && started) {
            show_message(L"RSSH PC1", L"Reverse tunnel start requested.");
        } else if (notify) {
            show_message(L"RSSH PC1", L"Failed to start reverse tunnel.");
        }
        if (do_refresh) refresh();
    }

    void stop_tunnel() {
        int pc1_socks_port = config_.get_int(L"pc1", L"pc1_socks_port", 10808);
        int pc2_tunnel_port = config_.get_int(L"pc1", L"pc2_tunnel_port", 31080);
        std::wstring reverse = L"*-R 127.0.0.1:" + std::to_wstring(pc2_tunnel_port) +
                               L":127.0.0.1:" + std::to_wstring(pc1_socks_port) + L"*";
        std::wstring script =
            L"Get-CimInstance Win32_Process | ? { $_.Name -like 'ssh*' -and $_.CommandLine -like " + rssh::ps_single_quote(reverse) + L" } "
            L"| % { Stop-Process -Id $_.ProcessId -Force }";
        rssh::run_capture(rssh::powershell_command(script), 8s);
    }

    void edit_config() {
        fs::path path = config_path();
        edit_config_file(path, [this, path] {
            config_ = rssh::load_ini(path);
            set_status_text(L"Config saved. Refreshing...");
            refresh();
        });
    }

    void generate_ssh_key(const fs::path& identity) {
        fs::create_directories(identity.parent_path());
        std::wstring command = L"ssh-keygen.exe -t ed25519 -N \"\" -f " + rssh::quote_arg(identity.wstring());
        auto result = rssh::run_capture(command, 20s);
        fs::path public_key = identity;
        public_key += L".pub";
        if (fs::exists(identity) && fs::exists(public_key)) {
            show_message(L"RSSH PC1", L"Generated SSH key pair.\n\nPublic key:\n" + public_key.wstring());
        } else {
            show_message(L"RSSH PC1", L"Failed to generate SSH key.\n\n" + result.output);
        }
    }

    void copy_public_key() {
        fs::path identity = rssh::resolve_path(paths_, config_.get(L"pc2", L"identity_file"));
        fs::path public_key = identity;
        public_key += L".pub";
        std::wstring key = rssh::trim(rssh::read_text_file(public_key));
        if (key.empty()) {
            show_message(L"RSSH PC1", L"PC1 public key is missing:\n" + public_key.wstring());
            return;
        }
        rssh::copy_to_clipboard(hwnd(), key);
        show_message(L"RSSH PC1", L"PC1 public SSH key copied. Paste it into PC2 when prompted.");
    }

    bool is_config_health_monitor_running() {
        std::wstring script =
            L"$p=Get-CimInstance Win32_Process | ? { "
            L"$_.Name -like 'powershell*' -and $_.CommandLine -like '*Watch-Pc1V2rayHealth.ps1*' "
            L"-and $_.CommandLine -notlike '*Get-CimInstance*' }; if($p){'OK'}";
        auto result = rssh::run_capture(rssh::powershell_command(script), 8s);
        return result.output.find(L"OK") != std::wstring::npos;
    }

    void start_config_health_monitor(bool notify) {
        if (is_config_health_monitor_running()) {
            if (notify) show_message(L"RSSH PC1", L"Config health monitor is already running.");
            return;
        }
        fs::path script = paths_.repo_root / L"tools" / L"Watch-Pc1V2rayHealth.ps1";
        fs::path log = paths_.repo_root / L"logs" / L"pc1-v2ray-health.log";
        if (!fs::exists(script)) {
            if (notify) show_message(L"RSSH PC1", L"Missing health monitor script:\n" + script.wstring());
            return;
        }
        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " +
                               rssh::quote_arg(script.wstring()) + L" -IntervalMinutes 10 -FailureThreshold 2 -LogFile " +
                               rssh::quote_arg(log.wstring());
        bool started = rssh::run_detached(command, paths_.repo_root);
        if (notify) show_message(L"RSSH PC1", started ? L"Config health monitor started." : L"Failed to start config health monitor.");
    }

    void stop_config_health_monitor(bool notify) {
        std::wstring script =
            L"Get-CimInstance Win32_Process | ? { "
            L"$_.Name -like 'powershell*' -and $_.CommandLine -like '*Watch-Pc1V2rayHealth.ps1*' "
            L"-and $_.CommandLine -notlike '*Get-CimInstance*' } | % { Stop-Process -Id $_.ProcessId -Force }";
        rssh::run_capture(rssh::powershell_command(script), 8s);
        if (notify) show_message(L"RSSH PC1", L"Config health monitor stop requested.");
    }

    void run_config_optimizer(bool apply_winner) {
        if (!apply_winner) {
            fs::path launcher = paths_.repo_root / L"tools" / L"Run-Pc1ConfigOptimizer.cmd";
            if (fs::exists(launcher)) {
                rssh::open_path(launcher);
                return;
            }
        }
        fs::path script = paths_.repo_root / L"tools" / L"Optimize-Pc1V2rayConfig.ps1";
        fs::path log = paths_.repo_root / L"logs" / L"pc1-config-optimizer-manual.log";
        if (!fs::exists(script)) {
            show_message(L"RSSH PC1", L"Missing optimizer script:\n" + script.wstring());
            return;
        }
        std::wstring command = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -File " +
                               rssh::quote_arg(script.wstring());
        if (apply_winner) command += L" -ApplyWinner";
        command += L" *> " + rssh::quote_arg(log.wstring());
        bool started = rssh::run_detached(command, paths_.repo_root);
        show_message(L"RSSH PC1", started ? L"Config optimizer started. Current v2rayN config is not changed by this action." :
                                            L"Failed to start config optimizer.");
    }

    void open_optimizer_results() {
        fs::path csv = paths_.repo_root / L"logs" / L"pc1-config-optimizer-results.csv";
        if (fs::exists(csv)) {
            rssh::open_path(csv);
            return;
        }
        rssh::open_path(paths_.repo_root / L"logs");
    }

    rssh::Paths paths_;
    rssh::IniConfig config_;
    std::atomic_bool watchdog_started_{false};
    std::atomic_bool watchdog_check_running_{false};
};

} // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    Pc1App app(instance);
    return app.run();
}

