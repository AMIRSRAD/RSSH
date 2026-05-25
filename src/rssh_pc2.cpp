#include "tray_app.h"

#include <filesystem>
#include <regex>
#include <sstream>

using namespace std::chrono_literals;
namespace fs = std::filesystem;

namespace {

class Pc2App final : public rssh::TrayApp {
public:
    explicit Pc2App(HINSTANCE instance)
        : TrayApp(instance, L"RSSH PC2"),
          paths_(rssh::discover_paths()),
          config_(rssh::load_ini(paths_.repo_root / L"config" / L"pc2.ini")) {}

private:
    void on_startup() override {
        ensure_config_file();
        config_ = rssh::load_ini(config_path());

        if (setup_bundle_status() != L"Ready") {
            show_message(L"RSSH PC2 first setup",
                         L"PC2 setup bundle is missing or incomplete.\n\n"
                         L"Copy the full pc2-usb-bundle folder to this PC, or edit config so bundle_root points to it.");
            edit_config();
            return;
        }

        if (needs_public_host_prompt()) {
            show_message(L"RSSH PC2 first setup",
                         L"PC2 needs its public IP/host for generated client links.\n\n"
                         L"Set public_host in the config, then Save.");
            edit_config();
            return;
        }

        if (pc1_public_key_status() != L"Ready") {
            fs::path key_path = pc1_public_key_path();
            fs::create_directories(key_path.parent_path());
            if (!fs::exists(key_path)) rssh::write_text_file_utf8_no_bom(key_path, L"");
            show_message(L"RSSH PC2 first setup",
                         L"Paste PC1's public SSH key into the next window and click Save.\n\n"
                         L"On PC1, use the app button: Copy PC1 public key.");
            edit_config_file(key_path, [this] {
                set_status_text(L"PC1 public key saved. You can now run setup/repair.");
                refresh();
                if (confirm(L"RSSH PC2 setup", L"Run PC2 setup/repair now with the saved PC1 public key?")) {
                    run_setup();
                }
            });
        }
    }

    std::vector<rssh::StatusItem> collect_status() override {
        int public_port = config_.get_int(L"pc2", L"public_port", 443);
        int ssh_port = config_.get_int(L"pc2", L"ssh_port", 2222);
        int tunnel_port = config_.get_int(L"pc2", L"tunnel_socks_port", 31080);

        return {
            {L"Repo root", paths_.repo_root.wstring()},
            {L"Setup bundle", setup_bundle_status()},
            {L"Public host", public_host_status()},
            {L"PC1 public key", pc1_public_key_status()},
            {L"sshd service", service_status(L"sshd")},
            {L"Xray Core task", task_status(L"Xray Core")},
            {L"Public Xray port " + std::to_wstring(public_port), rssh::status_from_bool(rssh::tcp_connect(L"127.0.0.1", public_port, 2s))},
            {L"SSH port " + std::to_wstring(ssh_port), rssh::status_from_bool(rssh::tcp_connect(L"127.0.0.1", ssh_port, 2s))},
            {L"Reverse tunnel SOCKS", tunnel_egress(tunnel_port)},
            {L"Windows proxy", windows_proxy_status(tunnel_port)},
            {L"Client link", client_link_summary()},
        };
    }

    std::vector<rssh::MenuAction> build_actions() override {
        return {
            {1001, L"Restart Xray", [this] { restart_xray(); }},
            {1002, L"Run setup/repair", [this] { run_setup(); }},
            {1003, L"Test all", [this] { refresh(); }},
            {1004, L"Copy v2rayNG link", [this] { copy_link(); }},
            {1005, L"Open logs", [this] { open_logs(); }},
            {1006, L"Edit config", [this] { edit_config(); }},
            {1007, L"Paste PC1 public key", [this] { edit_public_key(); }},
            {1008, L"Enable Windows proxy", [this] { set_windows_proxy(true); }},
            {1009, L"Disable Windows proxy", [this] { set_windows_proxy(false); }},
        };
    }

    std::wstring service_status(const std::wstring& name) {
        auto result = rssh::run_capture(rssh::powershell_command(L"(Get-Service " + name + L").Status"), 5s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring task_status(const std::wstring& name) {
        auto result = rssh::run_capture(rssh::powershell_command(L"(Get-ScheduledTask -TaskName " + rssh::ps_single_quote(name) + L").State"), 5s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring tunnel_egress(int tunnel_port) {
        std::wstring command = L"curl.exe -sS --proxy socks5h://127.0.0.1:" + std::to_wstring(tunnel_port) +
                               L" --ssl-no-revoke --max-time 8 https://ifconfig.me";
        auto result = rssh::run_capture(command, 10s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring windows_proxy_status(int tunnel_port) {
        std::wstring expected = L"socks=127.0.0.1:" + std::to_wstring(tunnel_port);
        std::wstring script =
            L"$p='HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings'; "
            L"$v=Get-ItemProperty -Path $p; "
            L"if($v.ProxyEnable -ne 1){'Disabled'} "
            L"elseif([string]$v.ProxyServer -eq " + rssh::ps_single_quote(expected) + L"){'OK'} "
            L"else{'Other: ' + [string]$v.ProxyServer}";
        auto result = rssh::run_capture(rssh::powershell_command(script), 5s);
        auto line = rssh::first_nonempty_line(result.output);
        return line.empty() ? L"FAIL" : line;
    }

    std::wstring client_link_summary() {
        std::wstring link = first_active_client_link();
        if (link.empty()) return L"missing";
        return link.size() > 72 ? link.substr(0, 72) + L"..." : link;
    }

    void restart_xray() {
        auto result = rssh::run_capture(rssh::powershell_command(
            L"Stop-ScheduledTask -TaskName 'Xray Core' -ErrorAction SilentlyContinue; "
            L"Start-ScheduledTask -TaskName 'Xray Core'; "
            L"(Get-ScheduledTask -TaskName 'Xray Core').State"), 10s);
        show_message(L"RSSH PC2", L"Xray restart result:\n" + result.output);
        refresh();
    }

    void set_windows_proxy(bool enabled) {
        int tunnel_port = config_.get_int(L"pc2", L"tunnel_socks_port", 31080);
        std::wstring proxy = L"socks=127.0.0.1:" + std::to_wstring(tunnel_port);
        std::wstring script;
        if (enabled) {
            script =
                L"$p='HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings'; "
                L"Set-ItemProperty -Path $p -Name ProxyEnable -Type DWord -Value 1; "
                L"Set-ItemProperty -Path $p -Name ProxyServer -Type String -Value " + rssh::ps_single_quote(proxy) + L"; "
                L"Set-ItemProperty -Path $p -Name ProxyOverride -Type String -Value '<local>'; "
                L"$sig='[DllImport(\"wininet.dll\", SetLastError=true)] public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);'; "
                L"$t=Add-Type -MemberDefinition $sig -Name WinInetRefresh -Namespace RSSH -PassThru; "
                L"$t::InternetSetOption([IntPtr]::Zero,39,[IntPtr]::Zero,0) | Out-Null; "
                L"$t::InternetSetOption([IntPtr]::Zero,37,[IntPtr]::Zero,0) | Out-Null; "
                L"'OK'";
        } else {
            script =
                L"$p='HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings'; "
                L"Set-ItemProperty -Path $p -Name ProxyEnable -Type DWord -Value 0; "
                L"$sig='[DllImport(\"wininet.dll\", SetLastError=true)] public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);'; "
                L"$t=Add-Type -MemberDefinition $sig -Name WinInetRefresh -Namespace RSSH -PassThru; "
                L"$t::InternetSetOption([IntPtr]::Zero,39,[IntPtr]::Zero,0) | Out-Null; "
                L"$t::InternetSetOption([IntPtr]::Zero,37,[IntPtr]::Zero,0) | Out-Null; "
                L"'OK'";
        }

        auto result = rssh::run_capture(rssh::powershell_command(script), 8s);
        if (result.exit_code == 0 && result.output.find(L"OK") != std::wstring::npos) {
            show_message(L"RSSH PC2", enabled ? L"Windows proxy enabled for this user." : L"Windows proxy disabled for this user.");
        } else {
            show_message(L"RSSH PC2", L"Failed to update Windows proxy.\n\n" + result.output);
        }
        refresh();
    }

    void run_setup() {
        fs::path bundle = bundle_root();
        fs::path script = bundle / L"Run-Pc2Setup.ps1";
        if (!fs::exists(script)) {
            show_message(L"RSSH PC2", L"Setup bundle is missing Run-Pc2Setup.ps1:\n" + script.wstring());
            return;
        }
        int public_port = config_.get_int(L"pc2", L"public_port", 443);
        std::wstring parameters = L"-NoProfile -ExecutionPolicy Bypass -File " + rssh::quote_arg(script.wstring()) +
                                  L" -BundleRoot " + rssh::quote_arg(bundle.wstring()) +
                                  L" -PublicPort " + std::to_wstring(public_port);
        if (!rssh::run_elevated(L"powershell.exe", parameters, bundle)) {
            show_message(L"RSSH PC2", L"Failed to launch setup as administrator.");
        }
    }

    void copy_link() {
        fs::path link_path = client_link_path();
        std::wstring link = first_active_client_link();
        if (link.empty()) {
            show_message(L"RSSH PC2", L"Client link file is empty or missing.");
            return;
        }
        rssh::copy_to_clipboard(hwnd(), link);
        show_message(L"RSSH PC2", L"Client link copied.");
    }

    void open_logs() {
        rssh::open_path(bundle_root());
    }

    void edit_config() {
        fs::path path = config_path();
        edit_config_file(path, [this, path] {
            config_ = rssh::load_ini(path);
            set_status_text(L"Config saved. Refreshing...");
            refresh();
        });
    }

    void edit_public_key() {
        fs::path key_path = pc1_public_key_path();
        fs::create_directories(key_path.parent_path());
        if (!fs::exists(key_path)) rssh::write_text_file_utf8_no_bom(key_path, L"");
        edit_config_file(key_path, [this] {
            set_status_text(L"PC1 public key saved. Refreshing...");
            refresh();
        });
    }

    fs::path config_path() const {
        return paths_.repo_root / L"config" / L"pc2.ini";
    }

    void ensure_config_file() {
        fs::path path = config_path();
        if (fs::exists(path) && !rssh::trim(rssh::read_text_file(path)).empty()) return;

        fs::create_directories(path.parent_path());
        std::wstring template_ini =
            L"[pc2]\n"
            L"public_host=PC2_PUBLIC_IP\n"
            L"public_port=443\n"
            L"ssh_port=2222\n"
            L"tunnel_socks_host=127.0.0.1\n"
            L"tunnel_socks_port=31080\n"
            L"sni=www.google.com\n"
            L"\n"
            L"[paths]\n"
            L"bundle_root=.\n"
            L"xray_config=generated\\config.json\n"
            L"client_link=generated\\v2rayng-links.txt\n";
        rssh::write_text_file_utf8_no_bom(path, template_ini);
    }

    fs::path first_existing_bundle(std::initializer_list<fs::path> candidates) const {
        for (const auto& candidate : candidates) {
            if (!candidate.empty() && fs::exists(candidate / L"Run-Pc2Setup.ps1") &&
                fs::exists(candidate / L"generated" / L"config.json") &&
                fs::exists(candidate / L"xray" / L"xray.exe")) {
                return candidate;
            }
        }
        return {};
    }

    fs::path bundle_root() const {
        fs::path configured = rssh::resolve_path(paths_, config_.get(L"paths", L"bundle_root"));
        fs::path found = first_existing_bundle({
            configured,
            paths_.repo_root / L"dist" / L"pc2-bundle",
            paths_.repo_root / L"dist" / L"pc2-usb-bundle",
            paths_.repo_root,
            paths_.exe_dir,
            paths_.exe_dir.parent_path(),
        });
        return found.empty() ? configured : found;
    }

    fs::path client_link_path() const {
        fs::path configured = rssh::resolve_path(paths_, config_.get(L"paths", L"client_link"));
        if (!configured.empty() && fs::exists(configured)) return configured;
        return bundle_root() / L"generated" / L"v2rayng-links.txt";
    }

    std::wstring setup_bundle_status() const {
        fs::path bundle = bundle_root();
        if (bundle.empty()) return L"missing";
        return fs::exists(bundle / L"Run-Pc2Setup.ps1") && fs::exists(bundle / L"xray" / L"xray.exe") &&
                       fs::exists(bundle / L"generated" / L"config.json")
                   ? L"Ready"
                   : L"missing";
    }

    bool needs_public_host_prompt() const {
        std::wstring host = config_.get(L"pc2", L"public_host");
        return host.empty() || host == L"PC2_PUBLIC_IP" || host == L"PC2_PUBLIC_IP_OR_HOST";
    }

    std::wstring public_host_status() const {
        return needs_public_host_prompt() ? L"missing" : config_.get(L"pc2", L"public_host");
    }

    fs::path pc1_public_key_path() const {
        return bundle_root() / L"pc1-public-key.pub";
    }

    std::wstring pc1_public_key_status() const {
        std::wstring key = rssh::trim(rssh::read_text_file(pc1_public_key_path()));
        return key.find(L"ssh-ed25519 ") == 0 || key.find(L"ssh-rsa ") == 0 ? L"Ready" : L"missing";
    }

    std::wstring with_configured_public_host(std::wstring link) const {
        std::wstring host = config_.get(L"pc2", L"public_host");
        int public_port = config_.get_int(L"pc2", L"public_port", 443);
        if (host.empty() || needs_public_host_prompt()) return link;

        size_t at = link.find(L'@');
        size_t query = link.find(L'?', at == std::wstring::npos ? 0 : at);
        if (at == std::wstring::npos || query == std::wstring::npos || at + 1 >= query) return link;

        std::wstring authority = host + L":" + std::to_wstring(public_port);
        link.replace(at + 1, query - at - 1, authority);
        return link;
    }

    std::wstring first_active_client_link() const {
        std::wstring content = rssh::read_text_file(client_link_path());
        std::wistringstream lines(content);
        std::wstring line;
        while (std::getline(lines, line)) {
            line = rssh::trim(line);
            if (line.find(L"vless://") == 0) return with_configured_public_host(line);
        }
        return L"";
    }

    rssh::Paths paths_;
    rssh::IniConfig config_;
};

} // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    Pc2App app(instance);
    return app.run();
}
