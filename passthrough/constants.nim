## 常量定义
const
  DefaultListenPort* = 9005
  RecvBufSize* = 64 * 1024
  ServiceName* = "PrinterRawPassthrough"
  ServiceDisplayName* = "Printer RAW Passthrough"
  ServiceDescription* = "TCP RAW 打印透传服务：监听多个端口并将数据写入对应打印机"
  ConfigFileName* = "passthrough.ini"
  LogFileName* = "passthrough.log"
