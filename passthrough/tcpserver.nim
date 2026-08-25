## TCP RAW 监听与透传
import std/[strformat, strutils, net, atomics, terminal, locks, typedthreads]
import ./[constants, logging, rawprint, types]

var
  gStopServer: Atomic[bool]
  gListenSockets: seq[net.Socket]
  gSocketsLock: Lock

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
  "未知（请核对是否为理光支持的 PCL6/PostScript）"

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
  logLine &"[{printerName}] #{jobNo} 收到 {payload.len} 字节，透传 ..."
  logLine &"[{printerName}] #{jobNo} 数据头: {payloadHexPreview(payload)} | 推测格式: {guessPayloadFormat(payload)}"
  if payload.len == 0:
    logLine &"[{printerName}] #{jobNo} 无数据，跳过打印"
    return
  logLine &"[{printerName}] #{jobNo} {analyzePrintPayload(payload)}"
  let (finalPayload, patched) = completePjlJobIfNeeded(payload)
  if patched:
    logLine &"[{printerName}] #{jobNo} 已自动补全 PJL 结束标记 (+{finalPayload.len - payload.len} 字节)"
  let (ok, written, err, detail) = sendRawToPrinter(
    printerName, addr finalPayload[0], finalPayload.len, &"RawPassthrough-{jobNo}", route.direct)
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

proc runPrintServer*(route: PrinterRoute) =
  let printerName = route.printer
  let port = route.port
  gStopServer.store(false)
  var server = net.newSocket(AF_INET, SOCK_STREAM, IPPROTO_TCP, buffered = false)
  server.setSockOpt(OptReuseAddr, true)
  try:
    server.bindAddr(Port(port), "0.0.0.0")
    server.listen()
  except CatchableError as e:
    logErr &"[{printerName}] 无法监听 0.0.0.0:{port} — {e.msg}"
    return
  registerListenSocket(server)
  defer:
    unregisterListenSocket(server)
    try: server.close()
    except CatchableError: discard
  logLine &"RAW 打印透传 | 打印机=\"{printerName}\" | 监听=0.0.0.0:{port}" &
    (if route.direct: " | 模式=TCP9100直连" else: " | 模式=假脱机(未出纸自动TCP回退)")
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
      logErr &"[{printerName}] accept/处理异常: {e.msg}"
  logLine &"[{printerName}] 服务循环已退出"

proc printServerBanner*(routes: seq[PrinterRoute]) =
  if gServiceMode:
    return
  echo ""
  styledEcho styleBright, fgCyan, "========== RAW 打印透传服务 =========="
  echo &"转发路由   : {routes.len} 条"
  for i, r in routes:
    let mode = if r.direct: "TCP9100直连" else: "假脱机+自动回退"
    echo &"  {i + 1}. {r.printer}  ->  0.0.0.0:{r.port}  ({mode})"
  echo "协议       : TCP RAW（客户端关闭连接即结束一单作业）"
  echo "按 Ctrl+C 停止服务"
  echo "======================================"
  echo ""

proc runPrintServerWorker(route: PrinterRoute) {.thread.} =
  runPrintServer(route)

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
    return
  var threads: seq[Thread[PrinterRoute]]
  for r in routes:
    var t: Thread[PrinterRoute]
    createThread(t, runPrintServerWorker, r)
    threads.add t
  for t in threads:
    joinThread(t)
  logLine "所有转发路由已退出"
