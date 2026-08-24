## 公共类型
type
  PrinterSummary* = object
    name*: string
    server*: string
    attributes*: uint32

  PrinterRoute* = object
    printer*: string
    port*: int

  AppConfig* = object
    routes*: seq[PrinterRoute]
