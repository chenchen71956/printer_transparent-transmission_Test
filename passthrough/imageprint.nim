## 图片打印：按 FHDDST（理光DDST）/ FHLEN1（联想）/ FHIMG1 帧头协议匹配后走驱动铺满 A4
import std/[strformat, strutils, os, times]
import winim
import winim/inc/gdiplus

const
  FhImgHeaderLen* = 11
  FhImgFlagPortrait* = 1'u8
  MagicRicohDdst* = "FHDDST"
  MagicLenovo* = "FHLEN1"
  MagicLegacy* = "FHIMG1"

type
  ImageProtocol* = enum
    ipNone
    ipRicohDdst   ## FHDDST → 理光 DDST 驱动
    ipLenovo      ## FHLEN1 → 联想图片驱动
    ipLegacy      ## FHIMG1 兼容
    ipRawImage    ## 裸 PNG/JPEG/BMP

  ImageJob* = object
    image*: seq[byte]
    portrait*: bool
    portraitKnown*: bool
    protocol*: ImageProtocol
    source*: string

proc magicEquals(data: openArray[byte]; magic: string): bool =
  if data.len < magic.len:
    return false
  for i, ch in magic:
    if data[i] != byte(ord(ch)):
      return false
  true

proc isPngBytes(data: openArray[byte]): bool =
  data.len >= 8 and
    data[0] == 0x89'u8 and data[1] == 0x50'u8 and data[2] == 0x4E'u8 and
    data[3] == 0x47'u8 and data[4] == 0x0D'u8 and data[5] == 0x0A'u8 and
    data[6] == 0x1A'u8 and data[7] == 0x0A'u8

proc isJpegBytes(data: openArray[byte]): bool =
  data.len >= 3 and data[0] == 0xFF'u8 and data[1] == 0xD8'u8 and data[2] == 0xFF'u8

proc isBmpBytes(data: openArray[byte]): bool =
  data.len >= 2 and data[0] == 0x42'u8 and data[1] == 0x4D'u8

proc detectFrameMagic*(data: openArray[byte]): ImageProtocol =
  if data.len < FhImgHeaderLen:
    return ipNone
  if magicEquals(data, MagicRicohDdst): return ipRicohDdst
  if magicEquals(data, MagicLenovo): return ipLenovo
  if magicEquals(data, MagicLegacy): return ipLegacy
  ipNone

proc isFramedImagePayload*(data: openArray[byte]): bool =
  detectFrameMagic(data) != ipNone

proc isImagePayload*(data: openArray[byte]): bool =
  isFramedImagePayload(data) or isPngBytes(data) or isJpegBytes(data) or isBmpBytes(data)

## 兼容旧名
proc isFhImgPayload*(data: openArray[byte]): bool = isFramedImagePayload(data)
proc isPngPayload*(data: openArray[byte]): bool = isImagePayload(data)

proc protocolLabel*(p: ImageProtocol): string =
  case p
  of ipRicohDdst: "理光DDST/FHDDST"
  of ipLenovo: "联想/FHLEN1"
  of ipLegacy: "兼容/FHIMG1"
  of ipRawImage: "裸图"
  of ipNone: "无"

proc readBeU32(data: openArray[byte]; offset: int): int =
  (int(data[offset]) shl 24) or (int(data[offset + 1]) shl 16) or
    (int(data[offset + 2]) shl 8) or int(data[offset + 3])

proc writeBytes(path: string; data: openArray[byte]) =
  let f = open(path, fmWrite)
  try:
    if data.len > 0:
      discard f.writeBuffer(unsafeAddr data[0], data.len)
  finally:
    f.close()

proc dumpUnrecognized*(data: openArray[byte]; prefix = "unrecognized") =
  try:
    let name = prefix & "_" & now().format("yyyyMMddHHmmssfff") & ".bin"
    writeBytes(getAppDir() / name, data)
  except CatchableError:
    discard

proc parseFramedImage(data: openArray[byte]; proto: ImageProtocol): tuple[ok: bool, job: ImageJob, err: string] =
  let flags = data[6]
  let imgLen = readBeU32(data, 7)
  if imgLen <= 0 or FhImgHeaderLen + imgLen > data.len:
    return (false, ImageJob(),
      &"{protocolLabel(proto)} 长度非法 header=11 imgLen={imgLen} total={data.len}")
  var img = newSeq[byte](imgLen)
  copyMem(addr img[0], unsafeAddr data[FhImgHeaderLen], imgLen)
  if not (isPngBytes(img) or isJpegBytes(img) or isBmpBytes(img)):
    let b0 = if img.len > 0: toHex(int(img[0]), 2) else: "--"
    let b1 = if img.len > 1: toHex(int(img[1]), 2) else: "--"
    return (false, ImageJob(), &"{protocolLabel(proto)} 内嵌不是图片，头={b0} {b1}")
  (true, ImageJob(
    image: img,
    portrait: (flags and FhImgFlagPortrait) != 0,
    portraitKnown: true,
    protocol: proto,
    source: protocolLabel(proto)), "")

proc parseImageJob*(data: openArray[byte]): tuple[ok: bool, job: ImageJob, err: string] =
  let framed = detectFrameMagic(data)
  if framed != ipNone:
    return parseFramedImage(data, framed)
  if isPngBytes(data) or isJpegBytes(data) or isBmpBytes(data):
    var img = newSeq[byte](data.len)
    copyMem(addr img[0], unsafeAddr data[0], data.len)
    return (true, ImageJob(
      image: img, portraitKnown: false, protocol: ipRawImage, source: "裸图"), "")
  (false, ImageJob(), "不是 FHDDST/FHLEN1/FHIMG1/PNG/JPEG/BMP")

proc loadBitmapFromBytes(data: openArray[byte]): tuple[ok: bool, bmp: ptr GpBitmap, err: string] =
  let hMem = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(data.len))
  if hMem == 0:
    return (false, nil, "GlobalAlloc 失败")
  let locked = GlobalLock(hMem)
  if locked == nil:
    discard GlobalFree(hMem)
    return (false, nil, "GlobalLock 失败")
  copyMem(locked, unsafeAddr data[0], data.len)
  discard GlobalUnlock(hMem)

  var stream: ptr IStream
  if CreateStreamOnHGlobal(hMem, TRUE, addr stream) != S_OK or stream == nil:
    discard GlobalFree(hMem)
    return (false, nil, "CreateStreamOnHGlobal 失败")
  defer: discard stream.lpVtbl.Release(stream)

  var movePos: LARGE_INTEGER
  movePos.QuadPart = 0
  discard stream.lpVtbl.Seek(stream, movePos, STREAM_SEEK_SET, nil)

  var bmp: ptr GpBitmap
  var status = GdipCreateBitmapFromStream(stream, addr bmp)
  if status == Ok and bmp != nil:
    return (true, bmp, "")

  let tmp = getTempDir() / ("fhimg_" & $getCurrentProcessId() & "_" & $GetTickCount() & ".img")
  try:
    writeBytes(tmp, data)
    status = GdipCreateBitmapFromFile(newWideCString(tmp), addr bmp)
    if status == Ok and bmp != nil:
      return (true, bmp, "")
    return (false, nil, &"加载图片失败 GDI+ status={ord(status)}")
  finally:
    try: removeFile(tmp)
    except CatchableError: discard

proc copyDevModeWithExtra(src: ptr DEVMODEW): seq[byte] =
  ## 必须连同 dmDriverExtra 私有数据一起拷贝，否则理光 DDST 等驱动常不出纸。
  if src == nil:
    return @[]
  let total = int(src.dmSize) + int(src.dmDriverExtra)
  if total < sizeof(DEVMODEW):
    return @[]
  result = newSeq[byte](total)
  copyMem(addr result[0], src, total)

proc grayDibFromGpBitmap(bmp: ptr GpBitmap): tuple[
    ok: bool, pixels: seq[byte], width, height, stride: int, err: string] =
  ## 对齐 Python Image.convert("L")：锁 32bpp 再转 8 位灰度，按 4 字节对齐行距。
  var imgW, imgH: UINT
  discard GdipGetImageWidth(cast[ptr GpImage](bmp), addr imgW)
  discard GdipGetImageHeight(cast[ptr GpImage](bmp), addr imgH)
  if imgW == 0 or imgH == 0:
    return (false, @[], 0, 0, 0, "图片宽高为 0")
  var rect: GpRect
  rect.X = 0
  rect.Y = 0
  rect.Width = INT(imgW)
  rect.Height = INT(imgH)
  var bd: BitmapData
  let lockStatus = GdipBitmapLockBits(bmp, addr rect, UINT(imageLockModeRead),
      pixelFormat32bppARGB, addr bd)
  if lockStatus != Ok:
    return (false, @[], 0, 0, 0, &"LockBits 失败 status={ord(lockStatus)}")
  defer: discard GdipBitmapUnlockBits(bmp, addr bd)

  let w = int(imgW)
  let h = int(imgH)
  let stride = ((w + 3) div 4) * 4
  var pixels = newSeq[byte](stride * h)
  let srcStride = int(bd.Stride)
  for y in 0 ..< h:
    let srcRow = cast[ptr UncheckedArray[byte]](cast[uint](bd.Scan0) + uint(y * abs(srcStride)))
    let dstRow = y * stride
    for x in 0 ..< w:
      let i = x * 4
      let b = int(srcRow[i])
      let g = int(srcRow[i + 1])
      let r = int(srcRow[i + 2])
      pixels[dstRow + x] = byte((r * 30 + g * 59 + b * 11) div 100)
  (true, pixels, w, h, stride, "")

proc sendImageJobToPrinter*(
    printerName: string; job: ImageJob;
    docName: string): tuple[ok: bool, written: int, err: string, detail: string] =
  ## 对齐能出纸的 Python print_relay：完整 DEVMODE + 灰度 DIB StretchDIBits，不用 GDI+ 往打印机 DC 画。
  if job.image.len == 0:
    return (true, 0, "", "空图片，未提交")

  var gdiSi: GdiplusStartupInput
  gdiSi.GdiplusVersion = 1
  var gdiToken: ULONG_PTR
  let gdiStatus = GdiplusStartup(addr gdiToken, addr gdiSi, nil)
  if gdiStatus != Ok:
    return (false, 0, &"GdiplusStartup 失败 status={ord(gdiStatus)}", "")
  defer: GdiplusShutdown(gdiToken)

  let (loaded, bmp, loadErr) = loadBitmapFromBytes(job.image)
  if not loaded:
    return (false, 0, loadErr, "")
  defer: discard GdipDisposeImage(cast[ptr GpImage](bmp))

  var imgW, imgH: UINT
  discard GdipGetImageWidth(cast[ptr GpImage](bmp), addr imgW)
  discard GdipGetImageHeight(cast[ptr GpImage](bmp), addr imgH)
  if imgW == 0 or imgH == 0:
    return (false, 0, "图片宽高为 0", "")
  let landscape = if job.portraitKnown: not job.portrait else: imgW > imgH

  let (grayOk, grayPixels, grayW, grayH, grayStride, grayErr) = grayDibFromGpBitmap(bmp)
  if not grayOk:
    return (false, 0, grayErr, "")

  var probe: HANDLE
  if OpenPrinterW(newWideCString(printerName), addr probe, nil) == 0:
    return (false, 0, &"OpenPrinter 失败, GetLastError={GetLastError()}", "")
  defer: discard ClosePrinter(probe)

  var needed: DWORD = 0
  discard GetPrinterW(probe, 2, nil, 0, addr needed)
  if needed == 0:
    return (false, 0, "GetPrinter 失败（无法取 DEVMODE）", "")
  var infoBuf = newSeq[byte](needed)
  if GetPrinterW(probe, 2, cast[LPBYTE](addr infoBuf[0]), needed, addr needed) == 0:
    return (false, 0, &"GetPrinter 失败, GetLastError={GetLastError()}", "")
  let info = cast[ptr PRINTER_INFO_2W](addr infoBuf[0])
  if info.pDevMode == nil:
    return (false, 0, "打印机无 DEVMODE", "")
  let driverName = if info.pDriverName == nil: "" else: $info.pDriverName

  var dmBuf = copyDevModeWithExtra(info.pDevMode)
  if dmBuf.len == 0:
    return (false, 0, "拷贝 DEVMODE 失败", "")
  let dm = cast[ptr DEVMODEW](addr dmBuf[0])
  dm[].dmFields = dm[].dmFields or DWORD(DM_PAPERSIZE or DM_ORIENTATION)
  dm[].dmPaperSize = int16(DMPAPER_A4)
  dm[].dmOrientation = if landscape: int16(DMORIENT_LANDSCAPE) else: int16(DMORIENT_PORTRAIT)

  let hdc = CreateDCW(newWideCString("WINSPOOL"), newWideCString(printerName), nil, dm)
  if hdc == 0:
    return (false, 0, &"CreateDC 失败, GetLastError={GetLastError()}", "")
  defer: discard DeleteDC(hdc)

  let pageW = GetDeviceCaps(hdc, HORZRES)
  let pageH = GetDeviceCaps(hdc, VERTRES)
  if pageW <= 0 or pageH <= 0:
    return (false, 0, &"无效可打印区域 {pageW}x{pageH}", "")

  var docNameW = newWideCString(docName)
  var di: DOCINFOW
  zeroMem(addr di, sizeof(DOCINFOW))
  di.cbSize = int32(sizeof(DOCINFOW))
  di.lpszDocName = cast[LPCWSTR](addr docNameW[0])
  if StartDocW(hdc, addr di) <= 0:
    return (false, 0, &"StartDoc 失败, GetLastError={GetLastError()}", "")
  if StartPage(hdc) <= 0:
    discard AbortDoc(hdc)
    return (false, 0, &"StartPage 失败, GetLastError={GetLastError()}", "")

  # BITMAPINFO + 256 级灰度调色板，等同 Python ImageWin.Dib(...convert("L")).draw
  const headerBytes = sizeof(BITMAPINFOHEADER) + 256 * sizeof(RGBQUAD)
  var bmiBuf = newSeq[byte](headerBytes)
  let bmi = cast[ptr BITMAPINFO](addr bmiBuf[0])
  bmi.bmiHeader.biSize = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth = LONG(grayW)
  bmi.bmiHeader.biHeight = -LONG(grayH)   # top-down
  bmi.bmiHeader.biPlanes = 1
  bmi.bmiHeader.biBitCount = 8
  bmi.bmiHeader.biCompression = BI_RGB
  bmi.bmiHeader.biClrUsed = 256
  let colors = cast[ptr UncheckedArray[RGBQUAD]](addr bmi.bmiColors[0])
  for i in 0 .. 255:
    colors[i].rgbBlue = BYTE(i)
    colors[i].rgbGreen = BYTE(i)
    colors[i].rgbRed = BYTE(i)
    colors[i].rgbReserved = 0

  discard SetStretchBltMode(hdc, HALFTONE)
  discard SetBrushOrgEx(hdc, 0, 0, nil)
  let drawn = StretchDIBits(
    hdc, 0, 0, pageW, pageH,
    0, 0, int32(grayW), int32(grayH),
    cast[pointer](addr grayPixels[0]), bmi, DIB_RGB_COLORS, SRCCOPY)
  if drawn == GDI_ERROR or drawn == 0:
    discard EndPage(hdc)
    discard EndDoc(hdc)
    return (false, 0, &"StretchDIBits 失败, GetLastError={GetLastError()}", "")

  discard EndPage(hdc)
  if EndDoc(hdc) <= 0:
    return (false, 0, &"EndDoc 失败, GetLastError={GetLastError()}", "")

  let orient = if landscape: "横向" else: "竖向"
  let via = if job.protocol == ipRicohDdst: "DDST/DIB" else: "驱动/DIB"
  let detail = &"协议={job.source} 经{via}({driverName}) {grayW}x{grayH} → {pageW}x{pageH}（A4 {orient}）"
  (true, job.image.len, "", detail)

proc sendImageToPrinter*(
    printerName: string; data: ptr byte; dataLen: int;
    docName: string): tuple[ok: bool, written: int, err: string, detail: string] =
  if dataLen <= 0:
    return (true, 0, "", "空数据，未提交")
  var view = newSeq[byte](dataLen)
  copyMem(addr view[0], data, dataLen)
  let (ok, job, err) = parseImageJob(view)
  if not ok:
    dumpUnrecognized(view)
    return (false, 0, err, "")
  sendImageJobToPrinter(printerName, job, docName)
