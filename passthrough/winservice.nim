## Windows 服务：CreateService(SERVICE_AUTO_START) + StartService / DeleteService
import std/[strformat, os]
import winim
import ./[constants, types, config, logging, printers, tcpserver]

var
  gStatusHandle: SERVICE_STATUS_HANDLE = 0
  gServiceStatus: SERVICE_STATUS
  gServiceNameW = newWideCString(ServiceName)

proc winErrMsg*(code: DWORD): string =
  &"Win32={code}"

proc reportServiceStatus(currentState: DWORD; exitCode: DWORD = NO_ERROR;
                         waitHint: DWORD = 0) =
  gServiceStatus.dwCurrentState = currentState
  gServiceStatus.dwWin32ExitCode = exitCode
  gServiceStatus.dwWaitHint = waitHint
  if currentState == SERVICE_START_PENDING:
    gServiceStatus.dwControlsAccepted = 0
    inc gServiceStatus.dwCheckPoint
  else:
    gServiceStatus.dwCheckPoint = 0
    if currentState == SERVICE_RUNNING:
      gServiceStatus.dwControlsAccepted =
        SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN
    else:
      gServiceStatus.dwControlsAccepted = 0
  discard SetServiceStatus(gStatusHandle, addr gServiceStatus)

proc serviceCtrlHandler(dwControl: DWORD) {.stdcall.} =
  case dwControl
  of SERVICE_CONTROL_STOP, SERVICE_CONTROL_SHUTDOWN:
    reportServiceStatus(SERVICE_STOP_PENDING, waitHint = 5000)
    logLine "收到停止信号"
    requestStopServer()
  of SERVICE_CONTROL_INTERROGATE:
    discard SetServiceStatus(gStatusHandle, addr gServiceStatus)
  else:
    discard

proc serviceMain(dwNumServicesArgs: DWORD; lpServiceArgVectors: ptr LPWSTR) {.stdcall.} =
  discard dwNumServicesArgs
  discard lpServiceArgVectors
  gServiceMode = true
  gStatusHandle = RegisterServiceCtrlHandlerW(
    cast[LPCWSTR](addr gServiceNameW[0]), serviceCtrlHandler)
  if gStatusHandle == 0:
    return
  zeroMem(addr gServiceStatus, sizeof(gServiceStatus))
  gServiceStatus.dwServiceType = SERVICE_WIN32_OWN_PROCESS
  reportServiceStatus(SERVICE_START_PENDING, waitHint = 3000)
  try:
    let cfg = loadConfig()
    reportServiceStatus(SERVICE_RUNNING)
    runPrintServers(cfg.routes)
    reportServiceStatus(SERVICE_STOPPED)
  except CatchableError as e:
    logErr &"服务启动失败: {e.msg}"
    reportServiceStatus(SERVICE_STOPPED, ERROR_SERVICE_SPECIFIC_ERROR)

proc runServiceDispatcher*(): bool =
  ## 由 SCM 启动时调用；成功则阻塞直到服务停止
  var table: array[2, SERVICE_TABLE_ENTRYW]
  table[0].lpServiceName = cast[LPWSTR](addr gServiceNameW[0])
  table[0].lpServiceProc = serviceMain
  table[1].lpServiceName = nil
  table[1].lpServiceProc = nil
  StartServiceCtrlDispatcherW(addr table[0]) != 0

proc serviceBinaryPath(): string =
  let exe = getAppFilename()
  &"\"{exe}\" --service"

proc waitServiceState(hService: SC_HANDLE; want: DWORD; timeoutMs: int): bool =
  let deadline = GetTickCount() + DWORD(timeoutMs)
  var st: SERVICE_STATUS
  while GetTickCount() < deadline:
    if QueryServiceStatus(hService, addr st) == 0:
      return false
    if st.dwCurrentState == want:
      return true
    sleep(200)
  false

proc stopServiceHandle(hService: SC_HANDLE) =
  var st: SERVICE_STATUS
  if QueryServiceStatus(hService, addr st) == 0:
    return
  if st.dwCurrentState == SERVICE_STOPPED:
    return
  discard ControlService(hService, SERVICE_CONTROL_STOP, addr st)
  discard waitServiceState(hService, SERVICE_STOPPED, 15000)

proc cmdInstall*(printerArg = ""; portArg = -1) =
  var cfg: AppConfig
  if printerArg.len > 0:
    cfg.routes.add PrinterRoute(
      printer: printerArg,
      port: if portArg > 0: portArg else: DefaultListenPort)
  else:
    try:
      cfg = choosePrintersAndPorts(if portArg > 0: portArg else: DefaultListenPort)
    except CatchableError as e:
      echo e.msg
      quit(1)

  saveConfig(cfg)
  echo &"已写入配置: {configPath()}"
  for i, r in cfg.routes:
    echo &"  route {i + 1}: {r.printer} -> 端口 {r.port}"

  let scm = OpenSCManagerW(nil, nil, SC_MANAGER_ALL_ACCESS)
  if scm == 0:
    let err = GetLastError()
    echo &"OpenSCManager 失败 ({winErrMsg(err)})。请以管理员身份运行。"
    quit(1)
  defer: discard CloseServiceHandle(scm)

  let binPath = serviceBinaryPath()
  var binPathW = newWideCString(binPath)
  var nameW = newWideCString(ServiceName)
  var displayW = newWideCString(ServiceDisplayName)

  var svc = OpenServiceW(scm, cast[LPCWSTR](addr nameW[0]), SERVICE_ALL_ACCESS)
  if svc != 0:
    echo "服务已存在，更新配置并重启..."
    stopServiceHandle(svc)
    if ChangeServiceConfigW(
        svc,
        SERVICE_WIN32_OWN_PROCESS,
        SERVICE_AUTO_START,
        SERVICE_ERROR_NORMAL,
        cast[LPCWSTR](addr binPathW[0]),
        nil, nil, nil, nil, nil,
        cast[LPCWSTR](addr displayW[0])) == 0:
      echo &"ChangeServiceConfig 失败 ({winErrMsg(GetLastError())})"
      discard CloseServiceHandle(svc)
      quit(1)
  else:
    svc = CreateServiceW(
      scm,
      cast[LPCWSTR](addr nameW[0]),
      cast[LPCWSTR](addr displayW[0]),
      SERVICE_ALL_ACCESS,
      SERVICE_WIN32_OWN_PROCESS,
      SERVICE_AUTO_START,
      SERVICE_ERROR_NORMAL,
      cast[LPCWSTR](addr binPathW[0]),
      nil, nil, nil, nil, nil)
    if svc == 0:
      let err = GetLastError()
      echo &"CreateService 失败 ({winErrMsg(err)})。"
      if err == ERROR_ACCESS_DENIED:
        echo "请以管理员身份运行。"
      quit(1)
    echo &"已创建服务: {ServiceName} (SERVICE_AUTO_START)"

  defer: discard CloseServiceHandle(svc)

  var descText = newWideCString(ServiceDescription)
  var desc: SERVICE_DESCRIPTIONW
  desc.lpDescription = cast[LPWSTR](addr descText[0])
  discard ChangeServiceConfig2W(svc, SERVICE_CONFIG_DESCRIPTION, addr desc)

  if StartServiceW(svc, 0, nil) == 0:
    let err = GetLastError()
    if err == ERROR_SERVICE_ALREADY_RUNNING:
      echo "服务已在运行。"
    else:
      echo &"StartService 失败 ({winErrMsg(err)})。可稍后: sc start {ServiceName}"
      quit(1)
  else:
    echo "StartService 成功，服务已启动。"

  echo ""
  echo &"开机自启已启用。服务名: {ServiceName}"
  echo &"二进制: {binPath}"
  echo &"日志:   {logPath()}"
  echo &"停止:   sc stop {ServiceName}  或  list_printers.exe remove"

proc cmdRemove*() =
  let scm = OpenSCManagerW(nil, nil, SC_MANAGER_ALL_ACCESS)
  if scm == 0:
    let err = GetLastError()
    echo &"OpenSCManager 失败 ({winErrMsg(err)})。请以管理员身份运行。"
    quit(1)
  defer: discard CloseServiceHandle(scm)

  var nameW = newWideCString(ServiceName)
  let svc = OpenServiceW(scm, cast[LPCWSTR](addr nameW[0]), SERVICE_ALL_ACCESS)
  if svc == 0:
    let err = GetLastError()
    if err == ERROR_SERVICE_DOES_NOT_EXIST:
      echo &"服务不存在: {ServiceName}"
      quit(0)
    echo &"OpenService 失败 ({winErrMsg(err)})"
    quit(1)
  defer: discard CloseServiceHandle(svc)

  echo "正在停止服务..."
  stopServiceHandle(svc)
  if DeleteService(svc) == 0:
    echo &"DeleteService 失败 ({winErrMsg(GetLastError())})"
    quit(1)
  echo &"已删除服务: {ServiceName}"
  let cfg = configPath()
  if fileExists(cfg):
    try:
      removeFile(cfg)
      echo &"已删除配置: {cfg}"
    except CatchableError as e:
      echo &"配置文件未能删除: {e.msg}"
