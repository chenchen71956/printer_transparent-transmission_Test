## 打印机枚举、属性显示、交互选择
import std/[strutils, strformat, terminal]
import winim
import ./[types, constants, rawprint, vendor]

proc wideToString(p: LPWSTR): string =
  if p == nil: return ""
  $p

proc attributeFlags(attrs: DWORD): seq[string] =
  var flags: seq[string]
  if (attrs and PRINTER_ATTRIBUTE_QUEUED) != 0: flags.add "Queued"
  if (attrs and PRINTER_ATTRIBUTE_DIRECT) != 0: flags.add "Direct"
  if (attrs and PRINTER_ATTRIBUTE_DEFAULT) != 0: flags.add "Default"
  if (attrs and PRINTER_ATTRIBUTE_SHARED) != 0: flags.add "Shared"
  if (attrs and PRINTER_ATTRIBUTE_NETWORK) != 0: flags.add "Network"
  if (attrs and PRINTER_ATTRIBUTE_HIDDEN) != 0: flags.add "Hidden"
  if (attrs and PRINTER_ATTRIBUTE_LOCAL) != 0: flags.add "Local"
  if (attrs and PRINTER_ATTRIBUTE_ENABLE_DEVQ) != 0: flags.add "EnableDevQ"
  if (attrs and PRINTER_ATTRIBUTE_KEEPPRINTEDJOBS) != 0: flags.add "KeepPrintedJobs"
  if (attrs and PRINTER_ATTRIBUTE_DO_COMPLETE_FIRST) != 0: flags.add "DoCompleteFirst"
  if (attrs and PRINTER_ATTRIBUTE_WORK_OFFLINE) != 0: flags.add "WorkOffline"
  if (attrs and PRINTER_ATTRIBUTE_ENABLE_BIDI) != 0: flags.add "EnableBidi"
  if (attrs and PRINTER_ATTRIBUTE_RAW_ONLY) != 0: flags.add "RawOnly"
  if (attrs and PRINTER_ATTRIBUTE_PUBLISHED) != 0: flags.add "Published"
  result = flags

proc statusText(status: DWORD): string =
  if status == 0:
    return "Ready / Normal"
  var parts: seq[string]
  if (status and PRINTER_STATUS_PAUSED) != 0: parts.add "Paused"
  if (status and PRINTER_STATUS_ERROR) != 0: parts.add "Error"
  if (status and PRINTER_STATUS_PENDING_DELETION) != 0: parts.add "PendingDeletion"
  if (status and PRINTER_STATUS_PAPER_JAM) != 0: parts.add "PaperJam"
  if (status and PRINTER_STATUS_PAPER_OUT) != 0: parts.add "PaperOut"
  if (status and PRINTER_STATUS_MANUAL_FEED) != 0: parts.add "ManualFeed"
  if (status and PRINTER_STATUS_PAPER_PROBLEM) != 0: parts.add "PaperProblem"
  if (status and PRINTER_STATUS_OFFLINE) != 0: parts.add "Offline"
  if (status and PRINTER_STATUS_IO_ACTIVE) != 0: parts.add "IOActive"
  if (status and PRINTER_STATUS_BUSY) != 0: parts.add "Busy"
  if (status and PRINTER_STATUS_PRINTING) != 0: parts.add "Printing"
  if (status and PRINTER_STATUS_OUTPUT_BIN_FULL) != 0: parts.add "OutputBinFull"
  if (status and PRINTER_STATUS_NOT_AVAILABLE) != 0: parts.add "NotAvailable"
  if (status and PRINTER_STATUS_WAITING) != 0: parts.add "Waiting"
  if (status and PRINTER_STATUS_PROCESSING) != 0: parts.add "Processing"
  if (status and PRINTER_STATUS_INITIALIZING) != 0: parts.add "Initializing"
  if (status and PRINTER_STATUS_WARMING_UP) != 0: parts.add "WarmingUp"
  if (status and PRINTER_STATUS_TONER_LOW) != 0: parts.add "TonerLow"
  if (status and PRINTER_STATUS_NO_TONER) != 0: parts.add "NoToner"
  if (status and PRINTER_STATUS_PAGE_PUNT) != 0: parts.add "PagePunt"
  if (status and PRINTER_STATUS_USER_INTERVENTION) != 0: parts.add "UserIntervention"
  if (status and PRINTER_STATUS_OUT_OF_MEMORY) != 0: parts.add "OutOfMemory"
  if (status and PRINTER_STATUS_DOOR_OPEN) != 0: parts.add "DoorOpen"
  if (status and PRINTER_STATUS_SERVER_UNKNOWN) != 0: parts.add "ServerUnknown"
  if (status and PRINTER_STATUS_POWER_SAVE) != 0: parts.add "PowerSave"
  if parts.len == 0: result = &"0x{status.toHex(8)}"
  else: result = parts.join(", ")

proc listPrinters*(): seq[PrinterSummary] =
  var needed, returned: DWORD
  discard EnumPrintersW(
    PRINTER_ENUM_LOCAL or PRINTER_ENUM_CONNECTIONS,
    nil, 4, nil, 0, addr needed, addr returned)
  if needed == 0:
    return @[]
  var buffer = newSeq[byte](needed)
  if EnumPrintersW(
      PRINTER_ENUM_LOCAL or PRINTER_ENUM_CONNECTIONS,
      nil, 4, addr buffer[0], needed, addr needed, addr returned) == 0:
    raise newException(OSError, &"EnumPrintersW 失败, 错误码={GetLastError()}")
  let infos = cast[ptr UncheckedArray[PRINTER_INFO_4W]](addr buffer[0])
  for i in 0 ..< int(returned):
    result.add PrinterSummary(
      name: wideToString(infos[i].pPrinterName),
      server: wideToString(infos[i].pServerName),
      attributes: uint32(infos[i].Attributes))

proc getDefaultPrinterName*(): string =
  var needed: DWORD = 0
  discard GetDefaultPrinterW(nil, addr needed)
  if needed == 0: return ""
  var buf = newSeq[WCHAR](needed)
  if GetDefaultPrinterW(cast[LPWSTR](addr buf[0]), addr needed) == 0:
    return ""
  $(cast[LPWSTR](addr buf[0]))

proc printPrinterProperties*(printerName: string) =
  var hPrinter: HANDLE
  var defaults: PRINTER_DEFAULTSW
  defaults.pDatatype = nil
  defaults.pDevMode = nil
  defaults.DesiredAccess = PRINTER_ACCESS_USE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, addr defaults) == 0:
    echo &"无法打开打印机 \"{printerName}\", 错误码={GetLastError()}"
    return
  defer: discard ClosePrinter(hPrinter)
  var needed: DWORD
  discard GetPrinterW(hPrinter, 2, nil, 0, addr needed)
  if needed == 0:
    echo "GetPrinterW 未返回数据"
    return
  var buffer = newSeq[byte](needed)
  if GetPrinterW(hPrinter, 2, addr buffer[0], needed, addr needed) == 0:
    echo &"GetPrinterW 失败, 错误码={GetLastError()}"
    return
  let info = cast[ptr PRINTER_INFO_2W](addr buffer[0])
  let attrs = attributeFlags(info.Attributes)
  let isDefault = printerName == getDefaultPrinterName()
  echo ""
  echo "========== 打印机属性 =========="
  echo &"名称          : {wideToString(info.pPrinterName)}"
  echo &"服务器        : {wideToString(info.pServerName)}"
  echo &"共享名        : {wideToString(info.pShareName)}"
  echo &"端口          : {wideToString(info.pPortName)}"
  echo &"驱动          : {wideToString(info.pDriverName)}"
  echo &"位置          : {wideToString(info.pLocation)}"
  echo &"注释          : {wideToString(info.pComment)}"
  echo &"分隔页        : {wideToString(info.pSepFile)}"
  echo &"打印处理器    : {wideToString(info.pPrintProcessor)}"
  echo &"数据类型      : {wideToString(info.pDatatype)}"
  echo &"参数          : {wideToString(info.pParameters)}"
  echo &"是否默认      : {isDefault}"
  echo &"属性标志      : 0x{info.Attributes.toHex(8)}"
  if attrs.len > 0:
    echo &"属性明细      : {attrs.join(\", \")}"
  echo &"优先级        : {info.Priority}"
  echo &"默认优先级    : {info.DefaultPriority}"
  echo &"开始时间      : {info.StartTime}"
  echo &"结束时间      : {info.UntilTime}"
  echo &"状态          : {statusText(info.Status)} (0x{info.Status.toHex(8)})"
  echo &"作业数        : {info.cJobs}"
  echo &"平均 PPM      : {info.AveragePPM}"
  let vendor = detectVendor(printerName)
  echo &"识别厂商      : {vendorLabel(vendor)}"
  echo &"分流策略      : {describeVendorStrategy(vendor)}"
  let passType = getPassthroughDatatypeForPrinter(printerName)
  echo &"透传数据类型  : {passType}"
  let tcpHost = getPrinterTcpHost(printerName)
  if tcpHost.len > 0:
    echo &"TCP 直连地址  : {tcpHost}:{DefaultPrinterTcpPort}"
  else:
    echo "TCP 直连地址  : 无法解析（请使用标准 TCP/IP 端口 IP_xxx.xxx.xxx.xxx）"
  if vendor == pvRicoh:
    echo "  (理光：PDA 开「理光 DDST 协议」发 FHDDST，经 DDST 驱动出纸)"
  elif vendor == pvLenovo:
    echo "  (联想：PDA 关「理光 DDST」发 FHLEN1；非图片可走 RAW/PCL)"
  if passType == "XPS_PASS":
    echo "  (V4/XPS 驱动：若 RAW 指令无输出，请改用 Generic/Text Only 或 TCP 9100 端口)"
  echo "================================"

proc promptSelect*(printers: seq[PrinterSummary]): int =
  while true:
    stdout.write &"请输入序号 (1-{printers.len})，或输入 q 退出: "
    stdout.flushFile()
    let line = stdin.readLine().strip()
    if line.len == 0: continue
    if line.toLowerAscii() in ["q", "quit", "exit"]: return -1
    try:
      let n = parseInt(line)
      if n >= 1 and n <= printers.len: return n - 1
      echo &"序号超出范围，请输入 1 到 {printers.len}"
    except ValueError:
      echo "请输入有效数字，或 q 退出"

proc promptPort*(defaultPort: int): int =
  while true:
    stdout.write &"请输入监听端口 [默认 {defaultPort}]: "
    stdout.flushFile()
    let line = stdin.readLine().strip()
    if line.len == 0: return defaultPort
    if line.toLowerAscii() in ["q", "quit", "exit"]: return -1
    try:
      let p = parseInt(line)
      if p >= 1 and p <= 65535: return p
      echo "端口范围应为 1-65535"
    except ValueError:
      echo "请输入有效端口号，回车使用默认值，或 q 退出"

proc printPrinterList*(printers: seq[PrinterSummary]) =
  let defaultName = getDefaultPrinterName()
  for i, p in printers:
    let mark = if p.name == defaultName: " [默认]" else: ""
    let kind =
      if (p.attributes and PRINTER_ATTRIBUTE_NETWORK) != 0: "网络"
      elif (p.attributes and PRINTER_ATTRIBUTE_LOCAL) != 0: "本地"
      else: "其他"
    echo &"  {i+1}. {p.name}  ({kind}){mark}"

proc printRoutesSummary*(routes: seq[PrinterRoute]) =
  if routes.len == 0:
    return
  echo ""
  styledEcho styleBright, "当前转发路由:"
  for i, r in routes:
    let v = detectVendor(r.printer)
    let mode = if r.direct or preferDirectTcp(v): "RAW直连优先" else: "假脱机/图片"
    echo &"  {i+1}. [{vendorLabel(v)}] {r.printer}  ->  端口 {r.port}  ({mode})"
  echo ""

proc promptYesNo*(prompt: string; defaultYes = false): int =
  ## 返回 1=是, 0=否, -1=取消
  let hint = if defaultYes: "Y/n" else: "y/N"
  while true:
    stdout.write &"{prompt} [{hint}]: "
    stdout.flushFile()
    let line = stdin.readLine().strip().toLowerAscii()
    if line.len == 0:
      return if defaultYes: 1 else: 0
    if line in ["y", "yes", "是"]: return 1
    if line in ["n", "no", "否"]: return 0
    if line in ["q", "quit", "exit"]: return -1
    echo "请输入 y/是 或 n/否，或 q 退出"

proc nextDefaultPort*(routes: seq[PrinterRoute]; basePort: int): int =
  var port = basePort
  while true:
    var used = false
    for r in routes:
      if r.port == port:
        used = true
        break
    if not used:
      return port
    inc port

proc choosePrintersAndPorts*(defaultPort: int = DefaultListenPort): AppConfig =
  styledEcho styleBright, "正在枚举打印机..."
  let printers = listPrinters()
  if printers.len == 0:
    raise newException(IOError, "未发现打印机。")
  echo ""
  styledEcho styleBright, &"共找到 {printers.len} 台打印机:"
  echo ""
  printPrinterList(printers)
  echo ""
  styledEcho styleDim, "可添加多台打印机，每台使用独立端口进行转发。"
  echo ""

  block setup:
    while true:
      let idx = promptSelect(printers)
      if idx < 0:
        if result.routes.len > 0:
          break setup
        raise newException(IOError, "已取消。")

      let chosen = printers[idx].name
      var added = false
      block addRoute:
        for r in result.routes:
          if r.printer == chosen:
            echo &"打印机 \"{chosen}\" 已在转发列表中，请选择其他打印机。"
            break addRoute
        echo ""
        styledEcho styleBright, fgCyan, &"已选择: {chosen}"
        printPrinterProperties(chosen)
        echo ""
        let suggested = nextDefaultPort(result.routes, defaultPort)
        while true:
          let port = promptPort(suggested)
          if port < 0:
            if result.routes.len > 0:
              break setup
            raise newException(IOError, "已取消。")
          var portUsed = false
          for r in result.routes:
            if r.port == port:
              echo &"端口 {port} 已被其他打印机使用，请重新输入。"
              portUsed = true
              break
          if portUsed:
            continue
          let vendor = detectVendor(chosen)
          let direct = preferDirectTcp(vendor)
          result.routes.add PrinterRoute(printer: chosen, port: port, direct: direct)
          styledEcho styleBright, fgGreen,
            &"已添加转发: [{vendorLabel(vendor)}] {chosen} -> 端口 {port}" &
            (if direct: " (联想→TCP9100优先)" else: "")
          echo describeVendorStrategy(vendor)
          printRoutesSummary(result.routes)
          added = true
          break

      if not added:
        continue

      if result.routes.len >= printers.len:
        echo "所有可用打印机均已添加。"
        break setup

      let again = promptYesNo("继续添加其他打印机？", defaultYes = false)
      if again < 0:
        if result.routes.len > 0:
          break setup
        raise newException(IOError, "已取消。")
      if again == 0:
        break setup

      echo ""
      styledEcho styleBright, "请选择下一台打印机:"
      echo ""
      printPrinterList(printers)
      echo ""

  if result.routes.len == 0:
    raise newException(IOError, "未配置任何转发路由。")

proc choosePrinterAndPort*(defaultPort: int = DefaultListenPort): AppConfig =
  choosePrintersAndPorts(defaultPort)
