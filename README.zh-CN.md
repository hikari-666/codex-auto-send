<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex 定时自动发送图标">
</p>

<h1 align="center">Codex 定时自动发送</h1>

<p align="center">
  设一次时间，依次发送 Windows 版 Codex 中所有能核对的草稿。<br>
  深色中文界面 · 实时倒计时 · 一个桌面入口
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ 下载 ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · MIT
</p>

> **新版：** 一键安排不同聊天、不同分栏中能核对的草稿，不用逐份确认。新界面把倒计时、目标时间和进度放在上方，程序和桌面快捷方式共用带终端符号的新图标。

## 安装或升级

1. [下载 ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip)，完整解压。
2. 双击 **安装.cmd**。无需管理员权限，不用另装 CLI、配置 API 密钥或搭建开发环境。
3. 双击桌面上的 **codex全屏自动点击发送**。这只会打开设置窗口，不会自动开始倒计时。

**运行条件：** Windows、Windows PowerShell 5.1，以及已登录的 Codex 桌面版。已在 Windows 11 24H2 x64（内部版本 <code>26100.2605</code>）验证。界面使用 WPF。

**从旧版升级：** 先取消旧计划并关闭定时发送器，再运行新版安装脚本。安装会更新原快捷方式和 <code>%LOCALAPPDATA%\CodexAutoSend</code> 下的文件。升级后需要重新设置计划；安装本身不会启动程序或发送消息。

## 安排多份草稿

1. 打开 Codex，提前写好要发送的草稿。计划会包含**所有能核对的非空草稿**，暂时不想发的内容请先从输入框移走。
2. 打开定时发送器，核对日期和时间，点击 **开始倒计时**。看到 **计划已就绪** 后核对草稿份数。没有能核对的草稿时，不会开始倒计时。
3. 保持 Codex 打开，电脑**唤醒且未锁屏**。到点后工具会恢复并前置 Codex，逐份复核后调用对应的发送按钮。
4. 倒计时期间，点击 **重新填写** 会撤销旧计划并保留日期和时间。开始发送后，点击 **停止后续** 可阻止还没调用的发送，无法撤回已经调用的操作。

<p align="center">
  <img src="assets/sender-window-preview.png" width="640" alt="Codex 定时发送窗口的三份草稿倒计时示例，使用演示数据">
  <br><sub>倒计时界面，使用演示数据。</sub>
</p>

### 哪些草稿会发

- **只处理开始时已经记录的草稿。** 后来新增的不会自动加入；被修改、删除或无法复核的会跳过。要纳入这些改动，请重新填写并开始。
- **不同聊天的相同文字分别处理。** 同一已保存草稿的临时镜像只算一次。仅靠可见分栏定位的草稿需要保持原分栏打开。执行时不要调整分栏或编辑草稿。
- **每次发送调用后随机等待 3～5 秒。** 切换聊天、复核或重试检查可能拉长实际间隔。每份最多检查两轮，轮间等 6 秒。一旦调用过发送按钮，即使调用异常也不会补发。
- **已验证的是文字。** 支持短消息、普通网址、标题、列表、引用和代码块等。带图片或文件附件的消息尚未验证实际发送，请手动发送。

结果反映发送按钮的调用情况，不代表已送达，请到对应聊天确认。锁屏，或错过一次计划发送时刻超过 60 秒，都会停止剩余任务。

## 默认时间怎么来的

默认取 **5 小时额度**的刷新时间。只有**周额度剩余为 0** 时才改用周额度。工具会在刷新时间上加 1 分钟，再向上取整到分钟。遇到跨午夜，请核对界面显示的目标日期。

工具先查本机最近 60 秒内可核验的额度事件；没有可用记录时，才通过 Codex 自带 CLI 的 [App Server](https://developers.openai.com/codex/app-server) 走标准输入输出调用只读的 <code>account/rateLimits/read</code>，不打开本地监听端口。两种查询方式都不会切到 Codex 窗口。读不到额度时可手动输入，后台结果不会覆盖手填时间。

## 源码与验证

ZIP 已包含可运行的 CMD，不需要自己构建。开发时请在能运行可信本地脚本的 **Windows PowerShell 5.1** 中进入仓库根目录：

~~~powershell
powershell.exe -NoProfile -File .\tools\build.ps1
Get-ChildItem .\tests\test-*.ps1 |
    Where-Object { $_.Name -notin 'test-installed-launch.ps1', 'test-minimized-window.ps1' } |
    ForEach-Object {
        powershell.exe -NoProfile -STA -File $_.FullName
        if ($LASTEXITCODE -ne 0) { throw "Check failed: $($_.Name)" }
    }
~~~

| 路径 | 用途 |
| --- | --- |
| <code>src/codex-send.ps1</code>、<code>src/gui-front.ps1</code> | 草稿核对、发送流程和 WPF 窗口 |
| <code>assets/</code> | 图标源文件、桌面 ICO 和图片 |
| <code>codex全屏自动点击发送.cmd</code> | 生成的独立运行程序 |
| <code>安装.cmd</code>、<code>install.ps1</code> | 当前用户的安装入口 |
| <code>tests/</code> | 自动检查和可选桌面检查 |

模拟测试覆盖跨聊天、多分栏、相同内容、改稿、停止、间隔和防重复。另外在独立 Windows 测试窗口验证了三次按钮调用，未发送真实草稿。Codex 改版后可能影响定位，无法复核目标时工具会跳过或停止。

## 隐私与许可

安装可离线完成。工具只读核对所需的本机草稿记录和聊天索引，在内存中保留计划，不自行上传草稿正文；实际消息由 Codex 应用发送。本地日志 <code>%TEMP%\codex-send.log</code> 记录时间、状态和计数，不记录草稿正文、标题或聊天编号。

额度查询的官方接口兜底使用 Codex 已有登录状态，工具不读取或复制凭据内容。仓库不包含私人日志、账号数据或草稿记录。

本项目是**非官方本地工具**。[MIT License](LICENSE) 只覆盖本项目代码。Codex 和 Codex/OpenAI 标志的相关权利归各自权利人所有。图标用于识别支持的应用，代码许可不授予商标权。
