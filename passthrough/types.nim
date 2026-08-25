## 公共类型
type
  PrinterSummary* = object
    name*: string
    server*: string
    attributes*: uint32

  PrinterRoute* = object
    printer*: string
    port*: int
    direct*: bool          ## true = 跳过假脱机，TCP 9100 直连打印机

  AppConfig* = object
    routes*: seq[PrinterRoute]
    defaultDirect*: bool   ## 全局 mode=direct
