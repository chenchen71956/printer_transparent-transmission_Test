## TCP RAW 监听与透传
import std/[strformat, net, atomics, terminal, locks, threads]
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

proc handleClient(client: net.Socket; printerName: string; jobNo: int) =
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
  if payload.len == 0:
    logLine &"[{printerName}] #{jobNo} 无数据，跳过打印"
    return
  let (ok, written, err) = sendRawToPrinter(
    printerName, addr payload[0], payload.len, &"RawPassthrough-{jobNo}")
  if ok: logOk &"[{printerName}] #{jobNo} 透传成功，已写入 {written} 字节"
  else: logErr &"[{printerName}] #{jobNo} 透传失败: {err} (已写 {written} 字节)"

proc requestStopServer*() =
  gStopServer.store(true)
  withLock gSocketsLock:
    for s in gListenSockets:
      try: s.close()
      except CatchableError: discard
    gListenSockets.setLen(0)

proc runPrintServer*(printerName: string; port: int) =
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
  logLine &"RAW 打印透传 | 打印机=\"{printerName}\" | 监听=0.0.0.0:{port}"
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
      handleClient(client, printerName, jobNo)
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
    echo &"  {i + 1}. {r.printer}  ->  0.0.0.0:{r.port}"
  echo "协议       : TCP RAW（客户端关闭连接即结束一单作业）"
  echo "按 Ctrl+C 停止服务"
  echo "======================================"
  echo ""

proc runPrintServerWorker(route: PrinterRoute) {.thread.} =
  runPrintServer(route.printer, route.port)

proc runPrintServers*(routes: seq[PrinterRoute]) =
  if routes.len == 0:
    logErr "未配置任何转发路由"
    return
  gStopServer.store(false)
  initLock(gSocketsLock)
  defer: deinitLock(gSocketsLock)
  printServerBanner(routes)
  if routes.len == 1:
    runPrintServer(routes[0].printer, routes[0].port)
    return
  var threads: seq[Thread[void]]
  for r in routes:
    var t: Thread[void]
    createThread(t, runPrintServerWorker, r)
    threads.add t
  for t in threads:
    joinThread(t)
  logLine "所有转发路由已退出"
