## 日志（控制台 / 服务写文件）
import std/[strformat, times, terminal, locks]
import ./config

var
  gServiceMode* = false
  gLogLock: Lock
  gLogLockReady = false

proc initServiceLogging*() =
  if not gLogLockReady:
    initLock(gLogLock)
    gLogLockReady = true

proc nowStamp*(): string =
  now().format("yyyy-MM-dd HH:mm:ss")

proc writeLogLine(line: string) =
  let f = open(logPath(), fmAppend)
  f.writeLine(line)
  f.close()

proc logLine*(msg: string) =
  let line = &"[{nowStamp()}] {msg}"
  if gServiceMode:
    try:
      if gLogLockReady:
        withLock gLogLock:
          writeLogLine(line)
      else:
        writeLogLine(line)
    except CatchableError:
      discard
  else:
    echo line

proc logOk*(msg: string) =
  if gServiceMode:
    logLine(msg)
  else:
    styledEcho styleBright, fgGreen, &"[{nowStamp()}] {msg}"

proc logErr*(msg: string) =
  if gServiceMode:
    logLine("ERROR: " & msg)
  else:
    styledEcho styleBright, fgRed, &"[{nowStamp()}] {msg}"
