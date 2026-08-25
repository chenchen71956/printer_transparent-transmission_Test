## 通过 Winspool 或 TCP 9100 向打印机写入 RAW 数据
import std/[strformat, strutils, net]
import winim
import ./constants

const
  PRINTER_DRIVER_XPS* = 0x00000002'u32

proc wideToString(p: LPWSTR): string =
  if p == nil: return ""
  $p

proc parseHostFromPortName(portName: string): string =
  var name = portName.strip()
  if name.len == 0:
    return ""
  let upper = name.toUpperAscii()
  if upper.startsWith("IP_"):
    name = name[3 .. ^1]
  elif upper.startsWith("PORTPROMPT:") or upper.startsWith("FILE:") or
       upper.startsWith("NUL:") or upper.startsWith("WSD-"):
    return ""
  let parts = name.split('.')
  if parts.len == 4:
    var validIp = true
    for p in parts:
      if p.len == 0:
        validIp = false
        break
      try:
        let n = parseInt(p)
        if n < 0 or n > 255:
          validIp = false
          break
      except ValueError:
        validIp = false
        break
    if validIp:
      return name
  if name.len > 0 and ':' notin name and not name.startsWith("\\"):
    return name
  ""

proc bytesContain(data: seq[byte]; pattern: openArray[byte]): bool =
  if pattern.len == 0 or data.len < pattern.len:
    return false
  for i in 0 .. data.len - pattern.len:
    var matched = true
    for j, b in pattern:
      if data[i + j] != b:
        matched = false
        break
    if matched:
      return true
  false

proc payloadTailHex*(data: seq[byte]; maxBytes = 16): string =
  if data.len == 0:
    return ""
  let start = max(0, data.len - maxBytes)
  var parts: seq[string]
  for i in start ..< data.len:
    parts.add toHex(int(data[i]), 2)
  parts.join(" ")

proc isPjlPayload(data: seq[byte]): bool =
  data.len >= 4 and data[0] == 0x1B'u8 and data[1] == 0x25'u8 and
    data[2] == 0x2D'u8 and data[3] == 0x31'u8

proc analyzePrintPayload*(data: seq[byte]): string =
  var parts: seq[string]
  parts.add "数据尾: " & payloadTailHex(data)
  if isPjlPayload(data):
    const eoj = [byte 0x40, 0x50, 0x4A, 0x4C, 0x20, 0x45, 0x4F, 0x4A]  # @PJL EOJ
    if bytesContain(data, eoj):
      parts.add "PJL 含 @PJL EOJ"
    else:
      parts.add "PJL 缺少 @PJL EOJ（将自动补全）"
    const langPcl = [byte 0x45, 0x4E, 0x54, 0x45, 0x52, 0x20, 0x4C, 0x41, 0x4E, 0x47, 0x55, 0x41, 0x47, 0x45, 0x3D, 0x50, 0x43, 0x4C]
    const langPs = [byte 0x45, 0x4E, 0x54, 0x45, 0x52, 0x20, 0x4C, 0x41, 0x4E, 0x47, 0x55, 0x41, 0x47, 0x45, 0x3D, 0x50, 0x4F, 0x53, 0x54, 0x53, 0x43, 0x52, 0x49, 0x50, 0x54]
    if bytesContain(data, langPcl):
      parts.add "语言=PCL"
    elif bytesContain(data, langPs):
      parts.add "语言=PostScript"
  if data.len > 0 and data[^1] != 0x0C'u8:
    parts.add "末尾无 FormFeed(0x0C)"
  parts.join(" | ")

proc completePjlJobIfNeeded*(data: seq[byte]): (seq[byte], bool) =
  ## 部分客户端 PJL 作业缺少结束标记，理光等设备会收数据但不启动打印。
  if not isPjlPayload(data):
    return (data, false)
  const eoj = [byte 0x40, 0x50, 0x4A, 0x4C, 0x20, 0x45, 0x4F, 0x4A]
  if bytesContain(data, eoj):
    return (data, false)
  const suffix = [
    byte 0x0C, 0x0D, 0x0A,
    0x40, 0x50, 0x4A, 0x4C, 0x20, 0x45, 0x4F, 0x4A, 0x0D, 0x0A,
    0x1B, 0x25, 0x2D, 0x31, 0x32, 0x33, 0x34, 0x35, 0x58, 0x0D, 0x0A
  ]
  var outData = data
  for b in suffix:
    outData.add b
  (outData, true)

proc makePclTestPage*(): seq[byte] =
  ## 最小 PCL 测试页，用于验证 TCP 9100 是否真正能出纸。
  const s = "\x1b%-12345X\r\n" &
    "@PJL JOB NAME=\"PassthroughTest\"\r\n" &
    "@PJL ENTER LANGUAGE=PCL\r\n" &
    "\x1bE\r\n" &
    "=== Printer RAW Passthrough Test ===\r\n" &
    "If you see this page, TCP 9100 works.\r\n" &
    "\x0c\x1bE\r\n" &
    "@PJL EOJ\r\n" &
    "\x1b%-12345X\r\n"
  result = @[]
  for i in 0 ..< s.len:
    result.add byte(ord(s[i]))

proc getPrinterTcpHost*(printerName: string): string =
  var hPrinter: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, nil) == 0:
    return ""
  defer: discard ClosePrinter(hPrinter)
  var needed: DWORD
  discard GetPrinterW(hPrinter, 2, nil, 0, addr needed)
  if needed == 0:
    return ""
  var buffer = newSeq[byte](needed)
  if GetPrinterW(hPrinter, 2, addr buffer[0], needed, addr needed) == 0:
    return ""
  let info = cast[ptr PRINTER_INFO_2W](addr buffer[0])
  parseHostFromPortName(wideToString(info.pPortName))

proc jobStatusText(status: DWORD): string =
  if status == 0:
    return "已完成"
  var parts: seq[string]
  if (status and JOB_STATUS_SPOOLING) != 0: parts.add "假脱机中"
  if (status and JOB_STATUS_PRINTING) != 0: parts.add "打印中"
  if (status and JOB_STATUS_PAUSED) != 0: parts.add "已暂停"
  if (status and JOB_STATUS_ERROR) != 0: parts.add "错误"
  if (status and JOB_STATUS_OFFLINE) != 0: parts.add "脱机"
  if (status and JOB_STATUS_PAPEROUT) != 0: parts.add "缺纸"
  if (status and JOB_STATUS_DELETED) != 0: parts.add "已删除"
  if (status and JOB_STATUS_PRINTED) != 0: parts.add "已打印"
  if parts.len == 0: result = &"0x{status.toHex(8)}"
  else: result = parts.join(", ")

proc detectPassthroughDatatype(hPrinter: HANDLE): string =
  var needed: DWORD = 0
  discard GetPrinterDriverW(hPrinter, nil, 8, nil, 0, addr needed)
  if needed > 0:
    var buffer = newSeq[byte](needed)
    if GetPrinterDriverW(
        hPrinter, nil, 8, cast[LPBYTE](addr buffer[0]), needed, addr needed) != 0:
      let info = cast[ptr DRIVER_INFO_8W](addr buffer[0])
      if (info.dwPrinterDriverAttributes and DWORD(PRINTER_DRIVER_XPS)) != 0:
        return "XPS_PASS"
  needed = 0
  discard GetPrinterDriverW(hPrinter, nil, 2, nil, 0, addr needed)
  if needed > 0:
    var buffer = newSeq[byte](needed)
    if GetPrinterDriverW(
        hPrinter, nil, 2, cast[LPBYTE](addr buffer[0]), needed, addr needed) != 0:
      let info = cast[ptr DRIVER_INFO_2W](addr buffer[0])
      if info.cVersion == 4:
        return "XPS_PASS"
  "RAW"

proc openPrinterForPassthrough(
    printerName: string; datatype: string): tuple[ok: bool, h: HANDLE, err: string] =
  var defaults: PRINTER_DEFAULTSW
  var dataTypeW = newWideCString(datatype)
  defaults.pDatatype = cast[LPWSTR](addr dataTypeW[0])
  defaults.pDevMode = nil
  defaults.DesiredAccess = PRINTER_ACCESS_USE
  var hPrinter: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, addr defaults) == 0:
    return (false, 0, &"OpenPrinter 失败, GetLastError={GetLastError()}")
  (true, hPrinter, "")

proc queryJobInfo(hPrinter: HANDLE; jobId: DWORD): tuple[
    found: bool, status: DWORD, totalPages, pagesPrinted, size: int, datatype, summary: string] =
  var needed: DWORD = 0
  discard GetJobW(hPrinter, jobId, 2, nil, 0, addr needed)
  if needed == 0:
    return (false, 0, 0, 0, 0, "", "无法读取作业状态")
  var buffer = newSeq[byte](needed)
  if GetJobW(hPrinter, jobId, 2, cast[LPBYTE](addr buffer[0]), needed, addr needed) == 0:
    return (false, 0, 0, 0, 0, "", &"GetJob 失败, GetLastError={GetLastError()}")
  let info = cast[ptr JOB_INFO_2W](addr buffer[0])
  let dt = $(info.pDatatype)
  let summary = &"作业#{jobId} 状态={jobStatusText(info.Status)}, 页数={info.TotalPages}, 已打印页={info.PagesPrinted}, 作业大小={info.Size} 字节, 数据类型={dt}"
  (true, info.Status, int(info.TotalPages), int(info.PagesPrinted), int(info.Size), dt, summary)

proc queryJobDetail(hPrinter: HANDLE; jobId: DWORD): string =
  let (_, _, _, _, _, _, summary) = queryJobInfo(hPrinter, jobId)
  summary

proc waitForJobComplete(hPrinter: HANDLE; jobId: DWORD; timeoutMs: int): string =
  let deadline = GetTickCount() + DWORD(timeoutMs)
  var lastDetail = ""
  while GetTickCount() < deadline:
    lastDetail = queryJobDetail(hPrinter, jobId)
    var needed: DWORD = 0
    discard GetJobW(hPrinter, jobId, 2, nil, 0, addr needed)
    if needed == 0:
      return lastDetail
    var buffer = newSeq[byte](needed)
    if GetJobW(hPrinter, jobId, 2, cast[LPBYTE](addr buffer[0]), needed, addr needed) == 0:
      return lastDetail
    let info = cast[ptr JOB_INFO_2W](addr buffer[0])
    let active = info.Status and (
      JOB_STATUS_SPOOLING or JOB_STATUS_PRINTING or JOB_STATUS_PAUSED)
    if active == 0:
      return lastDetail
    Sleep(100)
  lastDetail & " (等待作业结束超时)"

proc sendRawToTcp*(
    host: string; tcpPort: int; data: ptr byte; dataLen: int): tuple[
    ok: bool, written: int, err: string, detail: string] =
  if dataLen <= 0:
    return (true, 0, "", "空数据，未发送")
  if host.len == 0:
    return (false, 0, "无法解析打印机 IP/主机名", "")
  var sock = net.newSocket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
  sock.setSockOpt(OptNodelay, true)
  try:
    sock.connect(host, Port(tcpPort))
  except CatchableError as e:
    return (false, 0, "", &"TCP 连接 {host}:{tcpPort} 失败: {e.msg}")
  var offset = 0
  while offset < dataLen:
    let chunk = min(dataLen - offset, RecvBufSize)
    let sent = sock.send(cast[pointer](cast[uint](data) + uint(offset)), chunk)
    if sent <= 0:
      try: sock.close()
      except CatchableError: discard
      return (false, offset, &"TCP 发送中断，已发 {offset}/{dataLen} 字节", "")
    offset += sent
  Sleep(DWORD(TcpPrintSettleMs))
  try:
    sock.close()
  except CatchableError:
    discard
  (true, dataLen, "", &"TCP 直连 {host}:{tcpPort} 已发送 {dataLen} 字节并关闭写端（等待 {TcpPrintSettleMs}ms）")

proc sendRawToPrinterWithHandle(
    hPrinter: HANDLE; data: ptr byte; dataLen: int;
    docName, datatype: string): tuple[
    ok: bool, written: int, err: string, detail: string, needTcpFallback: bool] =
  var docNameW = newWideCString(docName)
  var dataTypeW = newWideCString(datatype)
  var docInfo: DOC_INFO_1W
  docInfo.pDocName = cast[LPWSTR](addr docNameW[0])
  docInfo.pOutputFile = nil
  docInfo.pDatatype = cast[LPWSTR](addr dataTypeW[0])
  let jobId = StartDocPrinterW(hPrinter, 1, cast[LPBYTE](addr docInfo))
  if jobId == 0:
    return (false, 0, &"StartDocPrinter 失败, GetLastError={GetLastError()}", "", false)
  if StartPagePrinter(hPrinter) == 0:
    discard EndDocPrinter(hPrinter)
    return (false, 0, &"StartPagePrinter 失败, GetLastError={GetLastError()}", "", false)
  var written: DWORD = 0
  var offset = 0
  while offset < dataLen:
    var chunkWritten: DWORD = 0
    let remain = dataLen - offset
    let chunk = min(remain, RecvBufSize)
    if WritePrinter(hPrinter, cast[LPVOID](cast[uint](data) + uint(offset)),
                    DWORD(chunk), addr chunkWritten) == 0:
      discard EndPagePrinter(hPrinter)
      discard EndDocPrinter(hPrinter)
      return (false, int(written),
        &"WritePrinter 失败, GetLastError={GetLastError()}", "", false)
    written += chunkWritten
    offset += int(chunkWritten)
    if chunkWritten == 0: break
  discard EndPagePrinter(hPrinter)
  if EndDocPrinter(hPrinter) == 0:
    return (false, int(written), &"EndDocPrinter 失败, GetLastError={GetLastError()}", "", false)
  if int(written) != dataLen:
    return (false, int(written), &"写入字节不完整: {written}/{dataLen}", "", false)

  var detail = &"假脱机模式 数据类型={datatype}, 已写入 {written} 字节"
  let jobDetail = waitForJobComplete(hPrinter, jobId, 5000)
  detail &= "; " & jobDetail
  let (_, _, totalPages, pagesPrinted, _, _, _) = queryJobInfo(hPrinter, jobId)
  var needTcpFallback = totalPages > 0 and pagesPrinted == 0

  if datatype == "XPS_PASS":
    detail &= "；提示: XPS/V4 驱动透传，若仍无输出请改用 TCP 直连"

  if "错误" in jobDetail or "脱机" in jobDetail or "缺纸" in jobDetail:
    return (false, int(written), "打印队列报告作业异常", detail, needTcpFallback)

  if needTcpFallback:
    detail &= "；假脱机未出纸，将尝试 TCP 9100 直连"

  (true, int(written), "", detail, needTcpFallback)

proc sendViaSpooler(
    printerName: string; data: ptr byte; dataLen: int;
    docName: string): tuple[ok: bool, written: int, err: string, detail: string, needTcpFallback: bool] =
  var probe: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr probe, nil) == 0:
    return (false, 0, &"OpenPrinter 失败, GetLastError={GetLastError()}", "", false)
  let datatype = detectPassthroughDatatype(probe)
  discard ClosePrinter(probe)

  let (opened, hPrinter, openErr) = openPrinterForPassthrough(printerName, datatype)
  if not opened:
    return (false, 0, openErr, "", false)
  defer: discard ClosePrinter(hPrinter)
  sendRawToPrinterWithHandle(hPrinter, data, dataLen, docName, datatype)

proc sendRawToPrinter*(
    printerName: string; data: ptr byte; dataLen: int;
    docName: string; useDirect = false): tuple[ok: bool, written: int, err: string, detail: string] =
  if dataLen <= 0:
    return (true, 0, "", "空数据，未提交打印作业")

  let host = getPrinterTcpHost(printerName)
  if useDirect:
    if host.len == 0:
      return (false, 0, "直连模式需要标准 TCP/IP 端口（可解析出打印机 IP）", "")
    return sendRawToTcp(host, DefaultPrinterTcpPort, data, dataLen)

  let (ok, written, err, detail, needTcp) = sendViaSpooler(printerName, data, dataLen, docName)
  if needTcp and host.len > 0:
    let (tcpOk, tcpWritten, tcpErr, tcpDetail) =
      sendRawToTcp(host, DefaultPrinterTcpPort, data, dataLen)
    if tcpOk:
      return (true, tcpWritten, "", detail & " -> " & tcpDetail)
    return (false, written, tcpErr, detail & "；TCP 回退失败: " & tcpDetail)
  if needTcp and host.len == 0:
    return (ok, written, err, detail & "；无法从打印机端口解析 IP，请在 Windows 中改用「标准 TCP/IP」端口(9100)")
  (ok, written, err, detail)

proc getPassthroughDatatypeForPrinter*(printerName: string): string =
  var hPrinter: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, nil) == 0:
    return "未知"
  defer: discard ClosePrinter(hPrinter)
  detectPassthroughDatatype(hPrinter)

proc sendTestPageToPrinter*(printerName: string): tuple[ok: bool, detail: string] =
  let host = getPrinterTcpHost(printerName)
  if host.len == 0:
    return (false, "无法解析打印机 TCP 地址，请检查是否为标准 TCP/IP 端口")
  let page = makePclTestPage()
  let (ok, _, err, detail) = sendRawToTcp(host, DefaultPrinterTcpPort, addr page[0], page.len)
  if ok:
    (true, &"已向 {host}:{DefaultPrinterTcpPort} 发送测试页; {detail}")
  else:
    (false, err & "; " & detail)
