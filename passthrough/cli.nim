## 命令行入口逻辑
import std/[strutils, strformat, os]
import winim
import ./[constants, types, printers, tcpserver, winservice, rawprint, vendor]

proc printUsage*() =
  echo """
用法:
  list_printers.exe                 交互选择打印机并前台监听（默认端口 9005，可添加多台）
  list_printers.exe <端口>          交互选择打印机，首台默认使用该端口
  list_printers.exe install         选打印机/端口后安装为开机自启服务并启动
  list_printers.exe install "打印机名" [端口]
  list_printers.exe remove          停止并删除服务
  list_printers.exe testprint "打印机名"  按厂商测试（联想PCL / 理光提示用FHDDST）
  list_printers.exe --service       （SCM 内部使用）

多打印机: 交互模式下可连续添加多台打印机，每台绑定独立 TCP 端口。
配置文件 passthrough.ini 示例:
  route=打印机A:9005
  route=打印机B:9006

注意: install / remove 需以管理员身份运行。
服务名: PrinterRawPassthrough
"""

proc runInteractive(portHint: int) =
  var cfg: AppConfig
  try:
    cfg = choosePrintersAndPorts(portHint)
  except CatchableError as e:
    echo e.msg
    return
  runPrintServers(cfg.routes)

proc run*() =
  if paramCount() >= 1:
    let cmd = paramStr(1).toLowerAscii()
    case cmd
    of "install":
      var printer = ""
      var port = -1
      if paramCount() >= 2:
        printer = paramStr(2)
      if paramCount() >= 3:
        try: port = parseInt(paramStr(3))
        except ValueError:
          echo &"端口无效: {paramStr(3)}"
          quit(1)
      cmdInstall(printer, port)
    of "remove", "uninstall":
      cmdRemove()
    of "testprint":
      if paramCount() < 2:
        echo "用法: list_printers.exe testprint \"打印机名\""
        quit(1)
      let name = paramStr(2)
      let vendor = detectVendor(name)
      echo &"打印机: {name}"
      echo &"识别厂商: {vendorLabel(vendor)}"
      echo &"策略: {describeVendorStrategy(vendor)}"
      if vendor == pvRicoh:
        echo "理光请用 PDA 开启「理光 DDST 协议」发送 FHDDST 帧验证，不再发送写死的 PCL 测试页。"
        quit(0)
      let host = getPrinterTcpHost(name)
      let addrStr = if host.len > 0: host & ":9100" else: "无法解析"
      echo &"TCP 地址: {addrStr}"
      let (ok, detail) = sendTestPageToPrinter(name)
      echo detail
      if not ok: quit(1)
    of "--service", "service":
      if not runServiceDispatcher():
        echo &"StartServiceCtrlDispatcher 失败 ({winErrMsg(GetLastError())})"
        echo "此参数应由 Windows 服务控制管理器调用。"
        quit(1)
    of "-h", "--help", "help", "/?":
      printUsage()
    else:
      var port = DefaultListenPort
      try:
        port = parseInt(paramStr(1))
        if port < 1 or port > 65535:
          echo "端口范围应为 1-65535"
          quit(1)
      except ValueError:
        echo &"未知命令: {paramStr(1)}"
        printUsage()
        quit(1)
      runInteractive(port)
  else:
    runInteractive(DefaultListenPort)
