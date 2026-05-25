#include "common.h"

#include <shellapi.h>
#include <shlobj.h>
#include <winsock2.h>
#include <ws2tcpip.h>

#include <algorithm>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace rssh {
namespace {

struct WsaSession {
    WsaSession() {
        WSADATA data{};
        WSAStartup(MAKEWORD(2, 2), &data);
    }
    ~WsaSession() { WSACleanup(); }
};

std::wstring module_path() {
    std::wstring buffer(MAX_PATH, L'\0');
    DWORD size = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    while (size == buffer.size()) {
        buffer.resize(buffer.size() * 2, L'\0');
        size = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    }
    buffer.resize(size);
    return buffer;
}

bool looks_like_repo(const fs::path& path) {
    return fs::exists(path / L"pc1" / L"Start-ReverseTunnel.ps1") &&
           fs::exists(path / L"pc2" / L"Run-Pc2Setup.ps1");
}

std::wstring read_pipe_text(HANDLE read_pipe) {
    std::string bytes;
    char buffer[4096];
    DWORD read = 0;
    while (ReadFile(read_pipe, buffer, sizeof(buffer), &read, nullptr) && read > 0) {
        bytes.append(buffer, buffer + read);
    }
    return widen_utf8(bytes);
}

} // namespace

std::wstring widen_utf8(const std::string& input) {
    if (input.empty()) return L"";
    int size = MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0);
    if (size <= 0) {
        size = MultiByteToWideChar(CP_ACP, 0, input.data(), static_cast<int>(input.size()), nullptr, 0);
        if (size <= 0) return L"";
        std::wstring output(size, L'\0');
        MultiByteToWideChar(CP_ACP, 0, input.data(), static_cast<int>(input.size()), output.data(), size);
        return output;
    }
    std::wstring output(size, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), output.data(), size);
    return output;
}

std::string narrow_utf8(const std::wstring& input) {
    if (input.empty()) return "";
    int size = WideCharToMultiByte(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0, nullptr, nullptr);
    std::string output(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), output.data(), size, nullptr, nullptr);
    return output;
}

std::wstring trim(std::wstring value) {
    auto not_space = [](wchar_t c) { return !iswspace(c); };
    value.erase(value.begin(), std::find_if(value.begin(), value.end(), not_space));
    value.erase(std::find_if(value.rbegin(), value.rend(), not_space).base(), value.end());
    return value;
}

std::wstring expand_env(std::wstring value) {
    DWORD needed = ExpandEnvironmentStringsW(value.c_str(), nullptr, 0);
    if (needed == 0) return value;
    std::wstring expanded(needed, L'\0');
    ExpandEnvironmentStringsW(value.c_str(), expanded.data(), needed);
    if (!expanded.empty() && expanded.back() == L'\0') expanded.pop_back();
    return expanded;
}

std::wstring quote_arg(const std::wstring& value) {
    std::wstring out = L"\"";
    for (wchar_t c : value) {
        if (c == L'\"') out += L"\\\"";
        else out += c;
    }
    out += L"\"";
    return out;
}

std::wstring ps_single_quote(const std::wstring& value) {
    std::wstring out = L"'";
    for (wchar_t c : value) {
        if (c == L'\'') out += L"''";
        else out += c;
    }
    out += L"'";
    return out;
}

Paths discover_paths() {
    Paths paths;
    paths.exe_dir = fs::path(module_path()).parent_path();

    wchar_t env_root[4096];
    DWORD env_size = GetEnvironmentVariableW(L"RSSH_ROOT", env_root, 4096);
    if (env_size > 0 && env_size < 4096 && looks_like_repo(env_root)) {
        paths.repo_root = fs::path(env_root);
        return paths;
    }

    fs::path current = paths.exe_dir;
    for (int i = 0; i < 8; ++i) {
        if (looks_like_repo(current)) {
            paths.repo_root = current;
            return paths;
        }
        if (!current.has_parent_path()) break;
        current = current.parent_path();
    }

    current = fs::current_path();
    for (int i = 0; i < 8; ++i) {
        if (looks_like_repo(current)) {
            paths.repo_root = current;
            return paths;
        }
        if (!current.has_parent_path()) break;
        current = current.parent_path();
    }

    paths.repo_root = paths.exe_dir;
    return paths;
}

IniConfig load_ini(const fs::path& path) {
    IniConfig config;
    std::ifstream file(path, std::ios::binary);
    if (!file) return config;

    std::stringstream ss;
    ss << file.rdbuf();
    std::wstring content = widen_utf8(ss.str());
    std::wistringstream lines(content);
    std::wstring section;
    std::wstring line;
    while (std::getline(lines, line)) {
        line = trim(line);
        if (line.empty() || line[0] == L'#' || line[0] == L';') continue;
        if (line.front() == L'[' && line.back() == L']') {
            section = trim(line.substr(1, line.size() - 2));
            continue;
        }
        size_t eq = line.find(L'=');
        if (eq == std::wstring::npos) continue;
        std::wstring key = trim(line.substr(0, eq));
        std::wstring value = trim(line.substr(eq + 1));
        config.values[section + L"." + key] = expand_env(value);
    }
    return config;
}

std::wstring IniConfig::get(const std::wstring& section, const std::wstring& key, const std::wstring& fallback) const {
    auto it = values.find(section + L"." + key);
    if (it == values.end() || it->second.empty()) return fallback;
    return it->second;
}

int IniConfig::get_int(const std::wstring& section, const std::wstring& key, int fallback) const {
    std::wstring value = get(section, key);
    if (value.empty()) return fallback;
    try {
        return std::stoi(value);
    } catch (...) {
        return fallback;
    }
}

fs::path resolve_path(const Paths& paths, const std::wstring& configured) {
    std::wstring expanded = expand_env(configured);
    if (expanded.empty()) return {};
    fs::path path(expanded);
    if (path.is_absolute()) return path;
    return paths.repo_root / path;
}

CommandResult run_capture(const std::wstring& command, std::chrono::milliseconds timeout) {
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    HANDLE read_pipe = nullptr;
    HANDLE write_pipe = nullptr;
    CreatePipe(&read_pipe, &write_pipe, &sa, 0);
    SetHandleInformation(read_pipe, HANDLE_FLAG_INHERIT, 0);

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdOutput = write_pipe;
    si.hStdError = write_pipe;

    PROCESS_INFORMATION pi{};
    std::wstring mutable_command = command;
    BOOL ok = CreateProcessW(nullptr, mutable_command.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
    CloseHandle(write_pipe);

    CommandResult result;
    if (!ok) {
        CloseHandle(read_pipe);
        result.exit_code = GetLastError();
        result.output = L"CreateProcess failed: " + std::to_wstring(result.exit_code);
        return result;
    }

    DWORD wait = WaitForSingleObject(pi.hProcess, static_cast<DWORD>(timeout.count()));
    if (wait == WAIT_TIMEOUT) {
        result.timed_out = true;
        TerminateProcess(pi.hProcess, 124);
    }
    result.output = read_pipe_text(read_pipe);
    GetExitCodeProcess(pi.hProcess, &result.exit_code);
    CloseHandle(read_pipe);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return result;
}

bool run_detached(const std::wstring& command, const fs::path& workdir) {
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION pi{};
    std::wstring mutable_command = command;
    std::wstring cwd = workdir.empty() ? L"" : workdir.wstring();
    BOOL ok = CreateProcessW(nullptr, mutable_command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                             cwd.empty() ? nullptr : cwd.c_str(), &si, &pi);
    if (!ok) return false;
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return true;
}

bool run_elevated(const std::wstring& file, const std::wstring& parameters, const fs::path& workdir) {
    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.lpVerb = L"runas";
    sei.lpFile = file.c_str();
    sei.lpParameters = parameters.c_str();
    std::wstring cwd = workdir.empty() ? L"" : workdir.wstring();
    sei.lpDirectory = cwd.empty() ? nullptr : cwd.c_str();
    sei.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&sei) == TRUE;
}

bool tcp_connect(const std::wstring& host, int port, std::chrono::milliseconds timeout) {
    WsaSession wsa;
    addrinfoW hints{};
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    std::wstring service = std::to_wstring(port);
    addrinfoW* results = nullptr;
    if (GetAddrInfoW(host.c_str(), service.c_str(), &hints, &results) != 0) return false;

    bool connected = false;
    for (addrinfoW* ai = results; ai && !connected; ai = ai->ai_next) {
        SOCKET s = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (s == INVALID_SOCKET) continue;

        u_long mode = 1;
        ioctlsocket(s, FIONBIO, &mode);
        int rc = connect(s, ai->ai_addr, static_cast<int>(ai->ai_addrlen));
        if (rc == 0) {
            connected = true;
        } else if (WSAGetLastError() == WSAEWOULDBLOCK) {
            fd_set write_set;
            FD_ZERO(&write_set);
            FD_SET(s, &write_set);
            timeval tv{};
            tv.tv_sec = static_cast<long>(timeout.count() / 1000);
            tv.tv_usec = static_cast<long>((timeout.count() % 1000) * 1000);
            if (select(0, nullptr, &write_set, nullptr, &tv) > 0) {
                int error = 0;
                int len = sizeof(error);
                getsockopt(s, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&error), &len);
                connected = (error == 0);
            }
        }
        closesocket(s);
    }
    FreeAddrInfoW(results);
    return connected;
}

bool open_path(const fs::path& path) {
    return reinterpret_cast<intptr_t>(ShellExecuteW(nullptr, L"open", path.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
}

bool copy_to_clipboard(HWND owner, const std::wstring& text) {
    if (!OpenClipboard(owner)) return false;
    EmptyClipboard();
    size_t bytes = (text.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (!memory) {
        CloseClipboard();
        return false;
    }
    void* data = GlobalLock(memory);
    memcpy(data, text.c_str(), bytes);
    GlobalUnlock(memory);
    SetClipboardData(CF_UNICODETEXT, memory);
    CloseClipboard();
    return true;
}

std::wstring read_text_file(const fs::path& path) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return L"";
    std::stringstream ss;
    ss << file.rdbuf();
    return widen_utf8(ss.str());
}

bool write_text_file_utf8_no_bom(const fs::path& path, const std::wstring& text) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    if (!file) return false;
    std::string bytes = narrow_utf8(text);
    file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    return true;
}

std::wstring powershell_command(const std::wstring& script) {
    return L"powershell.exe -NoProfile -ExecutionPolicy Bypass -Command " + quote_arg(script);
}

std::wstring status_from_bool(bool ok) {
    return ok ? L"OK" : L"FAIL";
}

std::wstring first_nonempty_line(const std::wstring& text) {
    std::wistringstream lines(text);
    std::wstring line;
    while (std::getline(lines, line)) {
        line = trim(line);
        if (!line.empty()) return line;
    }
    return L"";
}

} // namespace rssh

