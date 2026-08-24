## 日志（控制台 / 服务写文件）
import std/[strformat, times, terminal]
import ./config

var gServiceMode* = false

proc nowStamp*(): string =
  now().format("yyyy-MM-dd HH:mm:ss")

proc logLine*(msg: string) =
  let line = &"[{nowStamp()}] {msg}"
  if gServiceMode:
    try:
      let f = open(logPath(), fmAppend)
      defer: f.close()
      f.writeLine(line)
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
