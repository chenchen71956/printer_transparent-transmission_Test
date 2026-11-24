## TCP RAW 监听与透传
import std/[strformat, strutils, net, atomics, terminal, locks, nativesockets]
import ./[constants, logging, rawprint, imageprint, types, vendor]

var
  gStopServer: Atomic[bool]
  gListenSockets: seq[net.Socket]
  gSocketsLock: Lock

type ListenSlot = object
  server: net.Socket
  route: PrinterRoute
  jobNo: int

proc registerListenSocket(s: net.Socket) =
  withLock gSocketsLock:
    gListenSockets.add s

proc unregisterListenSocket(s: net.Socket) =
  withLock gSocketsLock:
    for i, sock in gListenSockets:
      if sock == s:
        gListenSockets.delete(i)
        break

proc guessPayloadFormat(data: seq[byte]): string =
  if data.len == 0:
    return "空"
  let framed = detectFrameMagic(data)
  if framed != ipNone:
    return protocolLabel(framed) & "（协议匹配→驱动铺满A4）"
  if isImagePayload(data):
    return "裸图片（走驱动铺满 A4）"
  if data.len >= 4 and data[0] == 0x1B'u8 and data[1] == 0x25'u8 and
     data[2] == 0x2D'u8 and data[3] == 0x31'u8:
    return "PCL/PJL (ESC%-1)"
  if data.len >= 2 and data[0] == 0x1B'u8 and data[1] == 0x40'u8:
    return "ESC/POS (ESC @)"
  if data.len >= 2 and data[0] == 0x25'u8 and data[1] == 0x21'u8:
    return "PostScript (%!)"
  if data.len >= 2 and data[0] == 0x5E'u8 and data[1] == 0x58'u8:
    return "ZPL (^X)"
  if data.len >= 4 and data[0] == 0x50'u8 and data[1] == 0x4B'u8:
    return "ZIP/PDF 类 (PK..)"
  "未知（非图片将按厂商策略处理）"

proc payloadHexPreview(data: seq[byte]; maxBytes = 16): string =
  let n = min(data.len, maxBytes)
  var parts: seq[string]
  for i in 0 ..< n:
    parts.add toHex(int(data[i]), 2)
  result = parts.join(" ")
  if data.len > n:
    result &= " ..."

proc handleClient(client: net.Socket; route: PrinterRoute; jobNo: int) =
  let printerName = route.printer
  defer: client.close()
  var peer = "unknown"
  try: peer = client.getPeerAddr()[0]
  except CatchableError: discard
  logLine &"[{printerName}] #{jobNo} 连接来自 {peer}"
  var payload = newSeq[byte]()
  var buf = newString(RecvBufSize)
  try:
    while true:
      let n = client.recv(addr buf[0], RecvBufSize)
      if n <= 0: break
      let oldLen = payload.len
      payload.setLen(oldLen + n)
      copyMem(addr payload[oldLen], addr buf[0], n)
  except CatchableError as e:
    logErr &"[{printerName}] #{jobNo} 接收异常: {e.msg}"
    return
  let vendor = detectVendor(printerName)
  logLine &"[{printerName}] #{jobNo} 收到 {payload.len} 字节 | 厂商={vendorLabel(vendor)}"
  logLine &"[{printerName}] #{jobNo} 数据头: {payloadHexPreview(payload)} | 推测格式: {guessPayloadFormat(payload)}"
  if payload.len == 0:
    logLine &"[{printerName}] #{jobNo} 无数据，跳过打印"
    return

  # 协议帧优先：FHDDST→理光DDST驱动；FHLEN1/FHIMG1/裸图→驱动铺满 A4
  if isImagePayload(payload):
    let framed = detectFrameMagic(payload)
    if framed == ipRicohDdst and vendor == pvLenovo:
      logLine &"[{printerName}] #{jobNo} 警告: 收到理光 FHDDST 帧但打印机名像联想，仍走驱动打印"
    elif framed == ipLenovo and vendor == pvRicoh:
      logLine &"[{printerName}] #{jobNo} 警告: 收到联想 FHLEN1 帧但打印机为理光，仍走 DDST 驱动打印"
    elif framed == ipRicohDdst:
      logLine &"[{printerName}] #{jobNo} 协议匹配 FHDDST → 理光 DDST 驱动"
    elif framed == ipLenovo:
      logLine &"[{printerName}] #{jobNo} 协议匹配 FHLEN1 → 联想图片驱动"
    let docPrefix = if framed == ipRicohDdst: "Ddst" else: "Img"
    let (ok, written, err, detail) = sendImageToPrinter(
      printerName, addr payload[0], payload.len, &"{docPrefix}Passthrough-{jobNo}")
    if detail.len > 0:
      logLine &"[{printerName}] #{jobNo} {detail}"
    if ok:
      logOk &"[{printerName}] #{jobNo} 图片已提交驱动打印，{written} 字节"
    else:
      logErr &"[{printerName}] #{jobNo} 图片打印失败: {err}"
    return

  # 理光：非 DDST 图片协议则拒绝（不写死 PCL RAW）
  if vendor == pvRicoh:
    dumpUnrecognized(payload, "ricoh_non_ddst")
    logErr &"[{printerName}] #{jobNo} 理光请发送 FHDDST 图片帧走 DDST，已拒绝非图片 RAW/PCL"
    return

  # 联想 / 未知：非图片走 RAW/PCL
  logLine &"[{printerName}] #{jobNo} {analyzePrintPayload(payload)}"
  let useDirect = route.direct or preferDirectTcp(vendor)
  let (finalPayload, patched) = completePjlJobIfNeeded(payload)
  if patched:
    logLine &"[{printerName}] #{jobNo} 已自动补全 PJL 结束标记 (+{finalPayload.len - payload.len} 字节)"
  let (ok, written, err, detail) = sendRawToPrinter(
    printerName, addr finalPayload[0], finalPayload.len, &"RawPassthrough-{jobNo}", useDirect)
  if detail.len > 0:
    logLine &"[{printerName}] #{jobNo} {detail}"
  if ok:
    if "TCP 直连" in detail:
      logOk &"[{printerName}] #{jobNo} 已通过 TCP 9100 直连发送 {written} 字节"
    else:
      logOk &"[{printerName}] #{jobNo} 数据已提交假脱机，已写入 {written} 字节"
  else: logErr &"[{printerName}] #{jobNo} 透传失败: {err} (已写 {written} 字节)"

proc requestStopServer*() =
  gStopServer.store(true)
  withLock gSocketsLock:
    for s in gListenSockets:
      try: s.close()
      except CatchableError: discard
    gListenSockets.setLen(0)

proc logListenStart(route: PrinterRoute) =
  let printerName = route.printer
  let port = route.port
  let vendor = detectVendor(printerName)
  let direct = route.direct or preferDirectTcp(vendor)
  logLine &"RAW 打印透传 | 打印机=\"{printerName}\" | 厂商={vendorLabel(vendor)} | 监听=0.0.0.0:{port}" &
    (if direct: " | 模式=TCP9100直连优先" else: " | 模式=假脱机/图片驱动")

proc openListenSocket(route: PrinterRoute): net.Socket =
  let printerName = route.printer
  let port = route.port
  result = net.newSocket(AF_INET, SOCK_STREAM, IPPROTO_TCP, buffered = false)
  result.setSockOpt(OptReuseAddr, true)
  try:
    result.bindAddr(Port(port), "0.0.0.0")
    result.listen()
  except CatchableError as e:
    raise newException(IOError, &"[{printerName}] 无法监听 0.0.0.0:{port} — {e.msg}")
  registerListenSocket(result)
  logListenStart(route)

proc runPrintServersSelect(routes: seq[PrinterRoute]) =
  ## 单线程 select 多端口监听，避免服务模式下嵌套 createThread 不稳定。
  var slots: seq[ListenSlot]
  for route in routes:
    try:
      let server = openListenSocket(route)
      slots.add ListenSlot(server: server, route: route, jobNo: 0)
    except CatchableError as e:
      logErr e.msg
  if slots.len == 0:
    logErr "所有路由监听均失败"
    return
  if slots.len < routes.len:
    logLine &"警告: 仅 {slots.len}/{routes.len} 条路由成功监听"
  while not gStopServer.load:
    var fds: seq[SocketHandle]
    for slot in slots:
      fds.add slot.server.getFd()
    if selectRead(fds, 500) <= 0:
      continue
    for idx, slot in slots.mpairs():
      if slot.server.getFd() notin fds:
        continue
      try:
        var client: net.Socket
        slot.server.accept(client)
        if gStopServer.load:
          try: client.close()
          except CatchableError: discard
          break
        inc slots[idx].jobNo
        handleClient(client, slot.route, slots[idx].jobNo)
      except CatchableError as e:
        if gStopServer.load: break
        logErr &"[{slot.route.printer}] accept/处理异常: {e.msg}"
  for slot in slots:
    unregisterListenSocket(slot.server)
    try: slot.server.close()
    except CatchableError: discard
    logLine &"[{slot.route.printer}] 服务循环已退出"
  logLine "所有转发路由已退出"

proc printServerBanner*(routes: seq[PrinterRoute]) =
  if gServiceMode:
    return
  echo ""
  styledEcho styleBright, fgCyan, "========== RAW 打印透传服务 =========="
  echo &"转发路由   : {routes.len} 条"
  echo "协议       : TCP RAW；按名称识别联想/理光自动分流"
  for i, r in routes:
    let v = detectVendor(r.printer)
    let mode = if r.direct or preferDirectTcp(v): "TCP9100优先" else: "假脱机/图片"
    echo &"  {i + 1}. [{vendorLabel(v)}] {r.printer} -> 0.0.0.0:{r.port} ({mode})"
    echo &"       {describeVendorStrategy(v)}"
  echo "按 Ctrl+C 停止服务"
  echo "======================================"
  echo ""

proc runPrintServer*(route: PrinterRoute) =
  gStopServer.store(false)
  let server = openListenSocket(route)
  defer:
    unregisterListenSocket(server)
    try: server.close()
    except CatchableError: discard
  var jobNo = 0
  while not gStopServer.load:
    try:
      var client: net.Socket
      server.accept(client)
      if gStopServer.load:
        try: client.close()
        except CatchableError: discard
        break
      inc jobNo
      handleClient(client, route, jobNo)
    except CatchableError as e:
      if gStopServer.load: break
      logErr &"[{route.printer}] accept/处理异常: {e.msg}"
  logLine &"[{route.printer}] 服务循环已退出"

proc runPrintServers*(routes: seq[PrinterRoute]) =
  if routes.len == 0:
    logErr "未配置任何转发路由"
    return
  gStopServer.store(false)
  initLock(gSocketsLock)
  defer: deinitLock(gSocketsLock)
  printServerBanner(routes)
  if routes.len == 1:
    runPrintServer(routes[0])
  else:
    runPrintServersSelect(routes)
