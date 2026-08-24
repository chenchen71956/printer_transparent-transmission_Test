## RAW 打印透传服务 — 入口
## 交互运行:   list_printers.exe [端口]     （可连续添加多台打印机，每台独立端口）
## 安装自启:   list_printers.exe install ["打印机名"] [端口]
## 卸载服务:   list_printers.exe remove
## 服务进程:   list_printers.exe --service
## 编译:       nim c -d:release --threads:on list_printers.nim

import passthrough/cli

when isMainModule:
  run()
