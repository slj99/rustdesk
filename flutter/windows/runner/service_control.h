#ifndef RUSTDESK_RUNNER_SERVICE_CONTROL_H_
#define RUSTDESK_RUNNER_SERVICE_CONTROL_H_

#include <windows.h>
#include <shellapi.h>
#include <winsvc.h>

#include <cstdio>
#include <cwchar>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <type_traits>

namespace service_control {

using ServiceHandle = std::unique_ptr<std::remove_pointer_t<SC_HANDLE>,
                                      decltype(&CloseServiceHandle)>;
constexpr DWORD kStopTimeoutMilliseconds = 30000;
constexpr DWORD kPollIntervalMilliseconds = 100;

inline DWORD StopService(SC_HANDLE service) {
  SERVICE_STATUS_PROCESS status{};
  DWORD bytes_needed = 0;
  if (!QueryServiceStatusEx(service, SC_STATUS_PROCESS_INFO,
                            reinterpret_cast<BYTE*>(&status), sizeof(status),
                            &bytes_needed)) {
    return GetLastError();
  }
  if (status.dwCurrentState == SERVICE_STOPPED) {
    return ERROR_SUCCESS;
  }
  if (status.dwCurrentState != SERVICE_STOP_PENDING) {
    SERVICE_STATUS stopped{};
    if (!ControlService(service, SERVICE_CONTROL_STOP, &stopped)) {
      const DWORD error = GetLastError();
      return error == ERROR_SERVICE_NOT_ACTIVE ? ERROR_SUCCESS : error;
    }
  }
  // The installer may remove files next; accepting STOP alone does not mean
  // the service has reached SERVICE_STOPPED.
  const ULONGLONG started = GetTickCount64();
  while (status.dwCurrentState != SERVICE_STOPPED) {
    if (GetTickCount64() - started >= kStopTimeoutMilliseconds) {
      return ERROR_TIMEOUT;
    }
    Sleep(kPollIntervalMilliseconds);
    if (!QueryServiceStatusEx(service, SC_STATUS_PROCESS_INFO,
                              reinterpret_cast<BYTE*>(&status), sizeof(status),
                              &bytes_needed)) {
      return GetLastError();
    }
  }
  return ERROR_SUCCESS;
}

inline DWORD RemoveService(const wchar_t* name) {
  ServiceHandle manager(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT),
                        CloseServiceHandle);
  if (!manager) {
    return GetLastError();
  }
  ServiceHandle service(
      OpenServiceW(manager.get(), name,
                   SERVICE_STOP | SERVICE_QUERY_STATUS | DELETE),
      CloseServiceHandle);
  if (!service) {
    const DWORD error = GetLastError();
    return error == ERROR_SERVICE_DOES_NOT_EXIST ? ERROR_SUCCESS : error;
  }
  const DWORD stopped = StopService(service.get());
  if (stopped != ERROR_SUCCESS) {
    // The uninstall script must still reach its taskkill cleanup.
    std::fwprintf(stderr,
                  L"Service did not stop cleanly: Windows error %lu\n", stopped);
  }
  if (DeleteService(service.get())) {
    return ERROR_SUCCESS;
  }
  const DWORD error = GetLastError();
  return error == ERROR_SERVICE_MARKED_FOR_DELETE ? ERROR_SUCCESS : error;
}

inline void ConfigureFailureActions(SC_HANDLE service) {
  // Recovery actions: a service process that dies unexpectedly -- an antivirus or
  // an endpoint tool terminating it, a machine coming back from a crash -- is put
  // back by the service control manager without a human and without waiting for the
  // next interactive logon. The delays grow, so a product that keeps killing us
  // cannot turn this into a restart storm, and the counters are cleared once a day
  // so the last action never runs out. This is the equivalent of the `sc failure`
  // line the script-based installation adds, for the path that registers the
  // service through the API instead.
  SC_ACTION actions[] = {
      {SC_ACTION_RESTART, 5000},
      {SC_ACTION_RESTART, 30000},
      {SC_ACTION_RESTART, 60000},
  };
  // winsvc.h spells this struct `SERVICE_FAILURE_ACTIONSW` (the A/W pair, plus a
  // `SERVICE_FAILURE_ACTIONS` alias picked by UNICODE); there is no
  // `SERVICE_FAILURE_ACTIONS_W`, which is a name that only looks right.
  SERVICE_FAILURE_ACTIONSW config{};
  config.dwResetPeriod = 86400;
  config.lpRebootMsg = nullptr;
  config.lpCommand = nullptr;
  // the member is `cActions` (count) in this struct, `nActions` does not exist
  config.cActions = static_cast<DWORD>(sizeof(actions) / sizeof(actions[0]));
  config.lpsaActions = actions;
  if (!ChangeServiceConfig2W(service, SERVICE_CONFIG_FAILURE_ACTIONS, &config)) {
    std::fwprintf(stderr,
                  L"Failed to set service recovery actions: Windows error %lu\n",
                  GetLastError());
  }
}

inline DWORD InstallService(const wchar_t* name, const wchar_t* executable,
                            bool rollback_on_failure) {
  if (!*executable || wcschr(executable, L'"')) {
    return ERROR_INVALID_PARAMETER;
  }
  const std::wstring binary_path =
      L"\"" + std::wstring(executable) + L"\" --service";
  const std::wstring display_name = std::wstring(name) + L" Service";
  ServiceHandle manager(
      OpenSCManagerW(nullptr, nullptr,
                     SC_MANAGER_CONNECT | SC_MANAGER_CREATE_SERVICE),
      CloseServiceHandle);
  if (!manager) {
    return GetLastError();
  }
  ServiceHandle service(
      CreateServiceW(manager.get(), name, display_name.c_str(),
                     SERVICE_START | DELETE | SERVICE_CHANGE_CONFIG,
                     SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START,
                     SERVICE_ERROR_NORMAL, binary_path.c_str(), nullptr,
                     nullptr, nullptr, nullptr, nullptr),
      CloseServiceHandle);
  const bool created = service != nullptr;
  // --after-install can reuse a registration. Preserve its executable and
  // account, as the previous create-then-start script did.
  if (!service && GetLastError() == ERROR_SERVICE_EXISTS) {
    service.reset(OpenServiceW(manager.get(), name,
                               SERVICE_START | SERVICE_CHANGE_CONFIG));
  }
  if (!service) {
    return GetLastError();
  }
  ConfigureFailureActions(service.get());
  if (StartServiceW(service.get(), 0, nullptr)) {
    return ERROR_SUCCESS;
  }
  const DWORD error = GetLastError();
  // Only manual Start Service restores stop-service=Y on failure. Other
  // installation paths retain the registration for a later startup attempt.
  if (rollback_on_failure && created && error != ERROR_SERVICE_ALREADY_RUNNING &&
      !DeleteService(service.get())) {
    const DWORD rollback_error = GetLastError();
    std::fwprintf(stderr,
                  L"Failed to roll back newly created service: Windows error %lu\n",
                  rollback_error);
  }
  return error == ERROR_SERVICE_ALREADY_RUNNING ? ERROR_SUCCESS : error;
}

inline DWORD RunCommand(int count, wchar_t** args) {
  constexpr int kRemoveArgumentCount = 4;
  constexpr int kInstallArgumentCount = 5;
  if (count < kRemoveArgumentCount) {
    return ERROR_BAD_ARGUMENTS;
  }
  if (!*args[3]) {
    return ERROR_INVALID_PARAMETER;
  }
  const std::wstring_view operation(args[2]);
  const bool rollback_on_failure = operation == L"create-service-with-rollback";
  if ((operation == L"create-service" || rollback_on_failure) &&
      count == kInstallArgumentCount) {
    return InstallService(args[3], args[4], rollback_on_failure);
  }
  if (operation == L"remove" && count == kRemoveArgumentCount) {
    return RemoveService(args[3]);
  }
  return ERROR_BAD_ARGUMENTS;
}

// Keep these commands in the existing runner so installation/removal can control
// services before loading librustdesk.dll or initializing the UI. A Rust-side
// handler would first require that DLL to load. The header-only implementation
// keeps main.cpp as a dispatch hook without adding a CMake source entry; it is
// compiled into the existing EXE, not a separately packaged helper.
inline std::optional<DWORD> HandleCommand(const wchar_t* command_line) {
  constexpr std::wstring_view option = L"--service-control";
  const std::wstring_view arguments(command_line);
  if (arguments.compare(0, option.size(), option) != 0 ||
      (arguments.size() > option.size() && arguments[option.size()] != L' ' &&
       arguments[option.size()] != L'\t')) {
    return std::nullopt;
  }
  int count = 0;
  wchar_t** args = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!args) {
    return GetLastError();
  }
  const DWORD result = RunCommand(count, args);
  LocalFree(args);
  if (result != ERROR_SUCCESS) {
    std::fwprintf(stderr,
                  L"RustDesk service control failed with Windows error %lu\n",
                  result);
  }
  return result;
}

}  // namespace service_control

#endif  // RUSTDESK_RUNNER_SERVICE_CONTROL_H_
