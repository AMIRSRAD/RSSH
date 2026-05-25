#pragma once

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <windows.h>

#include <chrono>
#include <filesystem>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

namespace rssh {

struct CommandResult {
    DWORD exit_code = 0;
    std::wstring output;
    bool timed_out = false;
};

struct IniConfig {
    std::unordered_map<std::wstring, std::wstring> values;

    std::wstring get(const std::wstring& section, const std::wstring& key, const std::wstring& fallback = L"") const;
    int get_int(const std::wstring& section, const std::wstring& key, int fallback) const;
};

struct Paths {
    std::filesystem::path exe_dir;
    std::filesystem::path repo_root;
};

std::wstring widen_utf8(const std::string& input);
std::string narrow_utf8(const std::wstring& input);
std::wstring trim(std::wstring value);
std::wstring expand_env(std::wstring value);
std::wstring quote_arg(const std::wstring& value);
std::wstring ps_single_quote(const std::wstring& value);

Paths discover_paths();
IniConfig load_ini(const std::filesystem::path& path);
std::filesystem::path resolve_path(const Paths& paths, const std::wstring& configured);

CommandResult run_capture(const std::wstring& command, std::chrono::milliseconds timeout);
bool run_detached(const std::wstring& command, const std::filesystem::path& workdir = {});
bool run_elevated(const std::wstring& file, const std::wstring& parameters, const std::filesystem::path& workdir = {});

bool tcp_connect(const std::wstring& host, int port, std::chrono::milliseconds timeout);
bool open_path(const std::filesystem::path& path);
bool copy_to_clipboard(HWND owner, const std::wstring& text);
std::wstring read_text_file(const std::filesystem::path& path);
bool write_text_file_utf8_no_bom(const std::filesystem::path& path, const std::wstring& text);

std::wstring powershell_command(const std::wstring& script);
std::wstring status_from_bool(bool ok);
std::wstring first_nonempty_line(const std::wstring& text);

} // namespace rssh
