## 配置读写（与 exe 同目录 passthrough.ini）
import std/[strutils, strformat, os]
import ./[constants, types]

proc appDir*(): string =
  getAppDir()

proc configPath*(): string =
  appDir() / ConfigFileName

proc logPath*(): string =
  appDir() / LogFileName

proc parseRouteValue*(val: string): PrinterRoute =
  ## 格式: 打印机名:监听端口[:direct]
  let parts = val.split(':')
  if parts.len < 2:
    raise newException(ValueError, &"路由格式无效（应为 打印机名:端口[:direct]）: {val}")
  if parts.len == 2:
    result.printer = parts[0].strip()
    let portStr = parts[1].strip()
    try:
      result.port = parseInt(portStr)
    except ValueError:
      raise newException(ValueError, &"路由端口无效: {val}")
  else:
    result.printer = parts[0 .. ^3].join(":").strip()
    let portStr = parts[^2].strip()
    let mode = parts[^1].strip().toLowerAscii()
    try:
      result.port = parseInt(portStr)
    except ValueError:
      raise newException(ValueError, &"路由端口无效: {val}")
    result.direct = mode in ["direct", "tcp", "9100", "1", "true", "yes"]
  if result.printer.len == 0:
    raise newException(ValueError, &"路由缺少打印机名: {val}")
  if result.port < 1 or result.port > 65535:
    raise newException(ValueError, &"路由端口超出范围: {result.port}")

proc saveConfig*(cfg: AppConfig) =
  if cfg.routes.len == 0:
    raise newException(IOError, "配置为空，无法保存")
  var lines: seq[string]
  if cfg.defaultDirect:
    lines.add "mode=direct"
  for r in cfg.routes:
    if r.direct:
      lines.add &"route={r.printer}:{r.port}:direct"
    else:
      lines.add &"route={r.printer}:{r.port}"
  writeFile(configPath(), lines.join("\n") & "\n")

proc loadConfig*(): AppConfig =
  let path = configPath()
  if not fileExists(path):
    raise newException(IOError, &"配置文件不存在: {path}（请先运行 install）")

  var legacyPrinter = ""
  var legacyPort = DefaultListenPort
  var hasLegacyPort = false

  for raw in readFile(path).splitLines():
    let line = raw.strip()
    if line.len == 0 or line.startsWith("#") or line.startsWith(";"):
      continue
    let kv = line.split('=', 1)
    if kv.len != 2:
      continue
    let key = kv[0].strip().toLowerAscii()
    let val = kv[1].strip()
    case key
    of "route":
      result.routes.add parseRouteValue(val)
    of "mode":
      result.defaultDirect = val.toLowerAscii() in ["direct", "tcp", "9100", "1", "true", "yes"]
    of "printer":
      legacyPrinter = val
    of "port":
      legacyPort = parseInt(val)
      hasLegacyPort = true
    else:
      discard

  if result.routes.len == 0 and legacyPrinter.len > 0:
    result.routes.add PrinterRoute(printer: legacyPrinter, port: legacyPort)
  elif result.routes.len == 0:
    raise newException(IOError, "配置缺少 route 或 printer")

  if hasLegacyPort and (legacyPort < 1 or legacyPort > 65535):
    raise newException(IOError, &"配置端口无效: {legacyPort}")

  var ports: seq[int]
  for r in result.routes:
    if r.printer.len == 0:
      raise newException(IOError, "配置中存在空的打印机名")
    if r.port < 1 or r.port > 65535:
      raise newException(IOError, &"配置端口无效: {r.port}")
    if r.port in ports:
      raise newException(IOError, &"配置中存在重复端口: {r.port}")
    ports.add r.port

  if result.defaultDirect:
    for i in 0 ..< result.routes.len:
      result.routes[i].direct = true
