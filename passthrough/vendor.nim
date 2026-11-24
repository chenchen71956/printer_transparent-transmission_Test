## 按打印机名称/驱动名识别厂商，决定 RAW(PCL) 或图片驱动路径
import std/strutils
import winim

type
  PrintVendor* = enum
    pvUnknown
    pvLenovo   ## 联想：TCP RAW / PCL 友好
    pvRicoh    ## 理光：多用 DDST，走驱动图片打印

proc containsAny(text, asciiKey, cnKey: string): bool =
  let lower = text.toLowerAscii()
  asciiKey.toLowerAscii() in lower or (cnKey.len > 0 and cnKey in text)

proc classifyText(text: string): PrintVendor =
  if text.len == 0:
    return pvUnknown
  if containsAny(text, "ricoh", "理光"):
    return pvRicoh
  if "ddst" in text.toLowerAscii():
    return pvRicoh
  if containsAny(text, "lenovo", "联想"):
    return pvLenovo
  pvUnknown

proc getPrinterDriverAndComment*(printerName: string): tuple[driver, comment: string] =
  var hPrinter: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, nil) == 0:
    return ("", "")
  defer: discard ClosePrinter(hPrinter)
  var needed: DWORD = 0
  discard GetPrinterW(hPrinter, 2, nil, 0, addr needed)
  if needed == 0:
    return ("", "")
  var buffer = newSeq[byte](needed)
  if GetPrinterW(hPrinter, 2, cast[LPBYTE](addr buffer[0]), needed, addr needed) == 0:
    return ("", "")
  let info = cast[ptr PRINTER_INFO_2W](addr buffer[0])
  let driver = if info.pDriverName == nil: "" else: $info.pDriverName
  let comment = if info.pComment == nil: "" else: $info.pComment
  (driver, comment)

proc detectVendor*(printerName: string): PrintVendor =
  ## 名称优先，驱动/注释兜底（共享名不含品牌时）。
  result = classifyText(printerName)
  if result != pvUnknown:
    return result
  let (driver, comment) = getPrinterDriverAndComment(printerName)
  result = classifyText(driver)
  if result != pvUnknown:
    return result
  result = classifyText(comment)

proc vendorLabel*(v: PrintVendor): string =
  case v
  of pvLenovo: "联想"
  of pvRicoh: "理光"
  of pvUnknown: "未知"

proc preferDirectTcp*(v: PrintVendor): bool =
  ## 联想 PCL 机适合 9100 直连；理光 DDST 不适合把 PCL 直灌。
  v == pvLenovo

proc describeVendorStrategy*(v: PrintVendor): string =
  case v
  of pvLenovo:
    "联想：FHLEN1→驱动铺满A4；其它→RAW/PCL（可 TCP9100）"
  of pvRicoh:
    "理光：FHDDST→DDST驱动铺满A4；拒绝 PCL RAW"
  of pvUnknown:
    "未知品牌：FHDDST/FHLEN1/图片→驱动；其它→RAW 透传"
