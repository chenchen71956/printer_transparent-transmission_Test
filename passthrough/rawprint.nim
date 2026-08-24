## 通过 Winspool 向打印机写入 RAW 数据
import std/strformat
import winim
import ./constants

proc sendRawToPrinter*(printerName: string; data: ptr byte; dataLen: int;
                       docName: string): tuple[ok: bool, written: int, err: string] =
  if dataLen <= 0:
    return (true, 0, "")
  var hPrinter: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr hPrinter, nil) == 0:
    return (false, 0, &"OpenPrinter 失败, GetLastError={GetLastError()}")
  defer: discard ClosePrinter(hPrinter)
  var docNameW = newWideCString(docName)
  var dataTypeW = newWideCString("RAW")
  var docInfo: DOC_INFO_1W
  docInfo.pDocName = cast[LPWSTR](addr docNameW[0])
  docInfo.pOutputFile = nil
  docInfo.pDatatype = cast[LPWSTR](addr dataTypeW[0])
  let jobId = StartDocPrinterW(hPrinter, 1, cast[LPBYTE](addr docInfo))
  if jobId == 0:
    return (false, 0, &"StartDocPrinter 失败, GetLastError={GetLastError()}")
  if StartPagePrinter(hPrinter) == 0:
    discard EndDocPrinter(hPrinter)
    return (false, 0, &"StartPagePrinter 失败, GetLastError={GetLastError()}")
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
      return (false, int(written), &"WritePrinter 失败, GetLastError={GetLastError()}")
    written += chunkWritten
    offset += int(chunkWritten)
    if chunkWritten == 0: break
  discard EndPagePrinter(hPrinter)
  if EndDocPrinter(hPrinter) == 0:
    return (false, int(written), &"EndDocPrinter 失败, GetLastError={GetLastError()}")
  if int(written) != dataLen:
    return (false, int(written), &"写入字节不完整: {written}/{dataLen}")
  (true, int(written), "")
