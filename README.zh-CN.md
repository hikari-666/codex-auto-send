<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex 定时自动发送图标">
</p>

<h1 align="center">Codex 定时自动发送</h1>

<p align="center">
  先定时间，随时改稿。到点依次发送 Windows 版 Codex 各聊天中的最新草稿。<br>
  液态玻璃 · 跟随系统 / 浅色 / 深色 · 实时倒计时 · 双击安装
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ 下载 ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · MIT
</p>

<p align="center">
  <img src="assets/sender-window-preview.png" width="620" alt="深色冰蓝液态玻璃界面、透明图标和主题切换">
  <br><img src="assets/sender-window-preview-light.png" width="620" alt="浅色冰蓝液态玻璃界面，保留纸飞机和相同布局">
  <br><sub>跨年示例 · 12 月 31 日 22:30，距离 1 月 1 日 01:30 还有 3 小时。使用演示时间在 Windows 上渲染。</sub>
</p>

> **倒计时期间可以随时改稿。** 即使现在一份草稿也没有，也能先定时。到点前新增的会加入，改过的发最新版，已清空的跳过。无需重启倒计时，也不用逐份确认。

## 安装或升级

1. [下载 ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip)，完整解压。
2. 双击 **安装.cmd**。无需管理员权限，不用另装 CLI、配置 API 密钥或搭建开发环境。
3. 双击桌面上的 **codex全屏自动点击发送**。这只会打开设置窗口，不会自动开始倒计时。

**运行条件**  Windows、Windows PowerShell 5.1 和已登录的 Codex 桌面版。界面使用 WPF。已在 Windows 11 24H2 x64（内部版本 <code>26100.2605</code>）和 Codex <code>26.1215.2850.0</code> 上验证最小化恢复、最大化及前台切换。

**升级**  请等正在执行的计划结束，或先取消计划，再关闭旧窗口并双击新版 **安装.cmd**。安装程序会更新 <code>%LOCALAPPDATA%\CodexAutoSend</code> 下的文件，复用原桌面快捷方式。安装不会启动计时器或发送消息。

## 安排多份草稿

1. 双击桌面快捷方式，设置日期和时间，点击 **开始倒计时**。此时只记时间，不会读取草稿或切换聊天。
2. 在 Codex 中继续写、改或清空草稿。**到点时会处理所有能定位的非空草稿**，包括其他聊天和分栏中的草稿。请提前移走暂时不想发的内容。
3. 保持 Codex 打开，电脑**唤醒且未锁屏**。到点后工具会恢复、最大化并前置 Codex，依次调用各输入框的发送按钮。没有草稿就结束。
4. 倒计时中可点 **取消** 或关闭窗口。点 **重新填写** 会撤销旧计划、保留输入的时间。开始执行后可点 **停止后续**，已执行的发送无法撤回。

### 哪些草稿会发

- **到点时查找一次聊天。** 例如设为 22:00 发送，21:59 新写的草稿也会加入。每个聊天轮到时，直接使用输入框里的最新内容。开始执行后才新增的聊天不会追加到这批任务。
- **不同聊天中的相同文字分别发送。** 同一草稿的临时副本只算一次。执行时请保留分栏布局，避免切换窗口。定位不到聊天或输入框时会跳过。若后台索引暂时不可读，工具只处理可见输入框并提示。
- **发送间隔随机 3～5 秒。** 切换聊天或等待按钮可用时，实际间隔可能更长。每份最多检查两轮，轮间等 6 秒。调用过发送按钮就不会补发，也不会改按回车。
- **已验证文字草稿。** 支持短消息、普通网址、标题、列表、引用和代码块。图片及文件上传状态未经验证，有文字的草稿可能连同附件一起发送。

结果反映发送按钮的调用情况，不代表已送达，请到对应聊天确认。锁屏，或错过一次计划发送时刻超过 60 秒，都会停止剩余任务。

## 默认时间怎么来的

默认取 **5 小时额度**的刷新时间。只有**周额度剩余为 0** 时才改用周额度。工具会在刷新时间上加 1 分钟，再向上取整到分钟。

右上角显示电脑的**当前时间**。下方的**发送日期**和**发送时间**对应同一个目标，跨午夜、月末或年末会自动填入正确的年月日。只改时间会保留所选日期。修改时，上方的目标预览会同步更新。

如果手动选择今天已经过去的时刻，点击开始时会询问是否改到明天。确认后，日期框和倒计时一起更新。点「重新填写」也会保留确认后的日期。

工具先查本机最近 60 秒内可核验的额度事件；没有可用记录时，才通过 Codex 自带 CLI 的 [App Server](https://developers.openai.com/codex/app-server) 走标准输入输出调用只读的 <code>account/rateLimits/read</code>，不打开本地监听端口。两种查询方式都不会切到 Codex 窗口。读不到额度时可手动输入，后台读取只会填充你还没改过的字段。

## 液态玻璃界面

冰蓝、薄荷绿、珍珠白和淡紫的液态玻璃光带保留了原版完整立体纸飞机、星点和卷曲尾迹。窗口图标及桌面 ICO 已去除外层黑底，使用透明背景。开始倒计时、重新填写等主按钮采用半透明的彩色材质，独立边缘折射和鼠标高光，不再由不透明渐变覆盖玻璃。右上角可选「系统」（默认跟随 Windows 应用主题）、「浅色」、「深色」；改变主题不会重置倒计时或输入。外观偏好单独保存在 %LOCALAPPDATA%\CodexAutoSend\ui-theme.txt。窄屏时飞机等比缩小，较矮屏幕可向下滚动到操作按钮。

- 玻璃效果只采样窗口自己的背景图层，不截取桌面、聊天或其他窗口。
- 窗口静止时复用已渲染的图像。关闭 Windows 动画后，高光不再跟随鼠标。
- 高对比度模式或渲染组件无法加载时使用静态界面。无需另装 .NET SDK、NuGet 包或图形工具。

在 Windows 复现两张截图：运行 `powershell.exe -NoProfile -STA -File tools/render-preview.ps1 -Theme Dark`，再将 Dark 改为 Light。还可添加 `-Phase Idle` 查看开始倒计时按钮。这些固定示例只在屏幕外绘图，不读额度或草稿，不启动定时发送。`tools/render-icon.ps1` 可从同一 WPF 矢量重新生成透明 PNG 与 7 种尺寸的 ICO。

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
| <code>src/codex-send.ps1</code>、<code>src/gui-front.ps1</code> | 草稿查找、发送流程和 WPF 窗口 |
| <code>src/liquid-glass.cs</code> | 玻璃折射、鼠标高光和标题栏配色，构建时嵌入 CMD |
| <code>assets/</code> | 图标源文件、桌面 ICO 和图片 |
| <code>codex全屏自动点击发送.cmd</code> | 生成的独立运行程序 |
| <code>安装.cmd</code>、<code>install.ps1</code> | 当前用户的安装入口 |
| <code>tests/</code> | 自动检查和可选桌面检查 |

界面测试覆盖最小、默认和大窗口布局，检查玻璃图层、静态回退、跨日与跨年、重新填写和完成页的唯一关闭按钮。另通过离线模拟额度验证了桌面快捷方式启动和退出。

模拟测试覆盖先定时后写稿、倒计时期间的新增和清空、发送间隔内的修改、跨聊天、分栏、相同内容、取消、间隔和防重复。独立 Windows 测试窗口中，4 个输入框有 1 个被清空，其余 3 个分别触发一次按钮，间隔为 4.92 秒和 3.73 秒。真实 Codex 只测试窗口恢复，未读取或发送真实草稿。Codex 改版可能影响输入框和按钮的识别。

## 隐私与许可

安装可离线完成。倒计时期间只在内存中保存时间。到点后，工具以只读方式读取本机草稿记录和聊天索引，定位聊天并去除重复记录。正文由 Codex 应用发送。本地日志 <code>%TEMP%\codex-send.log</code> 只记录时间、状态和计数，不记录草稿正文、标题或聊天编号。

额度查询使用 Codex 已有登录状态，工具不读取或复制凭据内容。仓库不含本机凭据、账号密码、聊天记录、真实任务编号、运行日志、状态数据库或个人配置。

界面改编自 Outori Nemuri 的 [LiquidGlass.WPF](https://github.com/OutoriNemuri/LiquidGlass.WPF/tree/e85082fccd38e9732230ec06054328fdad0e8fc4)，沿用其分层模板、背景采样和边缘折射方案。适配后的源码和 MIT 版权声明见 [src/liquid-glass.cs](src/liquid-glass.cs)，独立 CMD 也包含声明。

本项目由个人维护，是**非官方本地工具**。Codex、ChatGPT、Codex App 内置 CLI 和工具桥属于 OpenAI 产品，仓库不附带这些产品或其实现。第三方产品的许可和使用条款独立于本项目的 [MIT 许可](LICENSE)。Codex 和 OpenAI 标志的相关权利归各自权利人所有，代码许可不授予商标权。
