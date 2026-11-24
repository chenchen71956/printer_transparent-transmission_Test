## 常量定义
const
  DefaultListenPort* = 9005
  DefaultPrinterTcpPort* = 9100
  TcpPrintSettleMs* = 3000      ## TCP 发送后等待打印机处理（毫秒）
  RecvBufSize* = 64 * 1024
  ServiceName* = "PrinterRawPassthrough"
  ServiceDisplayName* = "Printer RAW Passthrough"
  ServiceDescription* = "TCP RAW 打印透传：FHDDST→理光DDST，FHLEN1→联想图片，联想其它→RAW/PCL"
  ConfigFileName* = "passthrough.ini"
  LogFileName* = "passthrough.log"
