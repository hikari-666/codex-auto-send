<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex 定时自动发送图标">
</p>

<h1 align="center">Codex 定时自动发送</h1>

<p align="center">
  设好时间，让准备好的 Codex 草稿按计划发送。<br>
  深色中文界面 · 实时倒计时 · 一个桌面入口
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ 下载 ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · WPF · MIT
</p>

---

## 四步安装

1. [下载 ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip)。
2. **完整解压 ZIP** 到普通文件夹，路径可以包含中文和空格。
3. 双击解压目录中的 **安装.cmd**，不需要管理员权限、开发环境或额外依赖。
4. 双击桌面上带新图标的 **codex全屏自动点击发送** 快捷方式。

安装使用 Windows 自带组件，将程序和图标写入 <code>%LOCALAPPDATA%\CodexAutoSend</code>，自动识别真实桌面位置，并创建一个自定义图标快捷方式。重复安装更新同一组文件和同名入口，不产生重复快捷方式。

**安装不会开始倒计时，也不会发送消息。** 请保留安装后的支持目录，以便桌面入口正常启动。

## 开始使用

1. 打开 Codex，先在目标聊天填好草稿，确保**只有一个聊天有非空草稿**。
2. 双击桌面入口。**界面初始化与最新额度查询并行进行**，减少串行等待；日期默认今天，时间默认选择**额度刷新后 1 分钟**，按分钟向上取整。
3. 核对完整目标日期和时间，点击 **开始倒计时**。
4. 保持 Codex 打开，电脑**唤醒且未锁屏**，等待执行。

### 额度选择规则

- **默认使用 5 小时额度的刷新时间。**
- **只有周额度剩余为 0 时，才使用周额度的刷新时间。** 两者都耗尽时仍选周额度，不比较哪个刷新更晚。
- 按接口返回的窗口时长识别：5 小时为 **300 分钟**，周限为 **10080 分钟**，不依赖界面位置或 primary/secondary 的排列。

### 双路径读取，不需要常驻

1. **本机快路径**：直接提取 Codex 会话文件中最近 **60 秒**内的完整额度事件。核对五小时/周限、登录文件修改时间、重置时刻和数据有效性后，直接填入时间，不启动 CLI、不联网。
2. **官方接口兜底**：记录缺失、过期、不完整、相互冲突或无法安全核验时，才通过已安装 Codex 自带 CLI 的[官方只读接口](https://developers.openai.com/codex/app-server)查询一次。没有有效结果则手动填写，不猜测。

本机读取思路参考[桌宠的额度事件处理](https://github.com/hikari-666/codex-GPT-desktop-pet/blob/main/app/enhanced_core.py)，使用 Windows 自带组件独立实现；不复制桌宠代码或素材，不读取或修改桌宠的数据、设置。

查询与界面初始化并行，结果就绪后尽快回填。**不恢复、不前置 Codex，不展开用量菜单，也不移动鼠标。** Codex 可以保持最小化；只有到达计划发送时刻，才恢复、最大化并切到前台。

本工具不另存额度缓存，不设置开机自启，不新增常驻进程；关闭后本次后台任务全部结束。官方接口兜底仍受网络延迟影响，不能保证任何情况下都秒出结果。

读取时仍可先填写时间，后台结果不会覆盖手动输入。读取结束后，“开始倒计时”按钮启用。接口不可用、未登录或超时时，时间栏留空并提示手动填写，不打开菜单兜底，也不使用固定时长代替。

默认时刻跨午夜、月末或年末时，实际目标会使用正确的未来日期，并在界面中显示完整日期。开始前可以修改日和时间；手动选择今天已经过去的时刻时，会询问是否改为明天。

倒计时期间，可点击 **重新填写** 撤销原倒计时，保留当前输入并返回编辑；再次开始前不会发送。点击 **取消** 或直接关闭窗口即可退出。开始执行后，请等待结果显示再关闭。执行发送操作后，显示 **“发送操作已执行，本次任务已结束。”**，完成页只保留一个 **关闭窗口** 按钮。

## 保留的功能

| 项目 | 行为 |
| --- | --- |
| 界面 | 深色中文窗口、统一桌面与程序图标、倒计时和进度 |
| 检查策略 | 最多 **2 轮**，轮间等待 **6 秒** |
| 窗口核验 | Codex 最小化时先恢复，再最大化并切到前台，确认桌面未锁定 |
| 草稿定位 | 将发送按钮绑定到所属输入区；支持短消息；多个聊天有草稿时停止 |
| 防重复 | 一旦尝试调用发送，就不重复补发，也不用 Enter 兜底 |
| 时间保护 | 单实例运行；错过目标时间超过 **60 秒**时取消 |

电脑锁屏或休眠时无法完成定时界面操作；恢复时如果已迟到超过 60 秒，本次任务会取消。

## 已验证环境

| 组件 | 已验证版本 |
| --- | --- |
| Windows | Windows 11 24H2 x64，内部版本 <code>26100.2605</code> |
| Windows PowerShell | <code>5.1.26100.2161</code> |
| Codex Windows 安装包 | <code>26.1201.5006.0</code> |
| Codex 自带 CLI | <code>0.174.0-alpha.17</code>（只读额度接口） |

后台额度读取要求 Codex 已安装且已登录，其自带 CLI 支持 <code>account/rateLimits/read</code>；无需另外安装 CLI 或配置 API 密钥。其他 Windows 和 Codex 版本尚未验证。当前发送界面识别使用 <code>ComposerLayoutBody-*</code> 和 <code>ProseMirror</code> 输入区；Codex 改版后可能需要适配。无法确认目标输入区或存在歧义时，程序会停止操作。

此前 <code>26.1120.6357.0</code> 对应的安装版本已由项目所有者实际发送验证。仓库整理时的安装、模拟和空闲窗口启动检查不会实际发送聊天草稿。

## 源码与检查

ZIP 已包含可直接运行的 CMD，普通用户不需要构建。

| 路径 | 用途 |
| --- | --- |
| <code>安装.cmd</code>、<code>install.ps1</code> | 双击安装入口与当前用户安装逻辑 |
| <code>codex全屏自动点击发送.cmd</code> | 构建后的独立运行程序 |
| <code>src/</code> | 现有发送逻辑与 WPF 界面源码 |
| <code>assets/</code> | 随项目提供的图标源文件、ICO 与应用标志 |
| <code>tools/build.ps1</code> | 从源码重新生成独立运行程序 |
| <code>tests/</code> | 日期边界、发送判断、安装和界面检查 |

开发者可在仓库目录中使用 Windows PowerShell 执行：

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\build.ps1
Get-ChildItem .\tests\test-*.ps1 | ForEach-Object {
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $_.FullName
    if ($LASTEXITCODE -ne 0) { throw "Check failed: $($_.Name)" }
}
~~~

检查覆盖五小时与周限的精确选择、结构化额度响应、UTF-8 无 BOM 管道通信、初始化与查询并行、关闭或界面创建失败时清理后台任务、手动输入保留、日期时间边界、最小化恢复顺序、重新填写撤销旧计划、短草稿与多草稿、防重复、中文和空格路径、首次与重复安装、快捷方式属性，以及完成页只有一个关闭按钮。额度协议测试使用本地合成 CLI，不访问真实账号，也不发送草稿。

实机最小化检查需要已打开 Codex，执行 <code>powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\test-minimized-window.ps1 -Live</code>。它只短暂最小化、恢复窗口，用合成空输入替代真实草稿读取，不发送消息；默认测试列表会跳过此项。

## 第三方产品

Codex、ChatGPT，以及 Codex App 内置的 CLI 和工具桥均为 OpenAI 产品。本仓库是个人维护的**非官方本地适配工具**，不附带 Codex App、其 CLI 或官方工具桥的实现。

OpenAI 产品及其他第三方组件适用各自的许可和条款，独立于本仓库的 MIT License。

## 隐私

- 仓库不包含本机凭据、密码、聊天记录、真实任务 UUID、运行日志、数据库或个人配置。
- 程序不需要 API 密钥，不生成随机凭据。快路径只检查登录文件是否存在及其修改时间，不打开凭据内容；适配代码不复制或保存凭据、密码、Cookies 或 Codex 配置。接口兜底由官方 CLI 使用本机既有登录状态。
- 本地快路径只从会话文件中提取额度窗口、使用比例、重置时刻和事件时间；其他内容不作展示、复制或保存。到达发送时刻，为定位目标输入区才将当前草稿读取到内存中；本适配工具不上传草稿正文，真正的消息发送由已有的 Codex 应用处理。
- 双击安装没有网络请求，也不自动发送消息。本地状态日志 <code>%TEMP%\codex-send.log</code> 只记录时间、状态和字符数，不保存草稿正文。

## 许可

仓库已有的 [MIT License](LICENSE) 仅覆盖本项目代码。

图标中的 Codex/OpenAI 标志来自已安装应用，用于识别所支持的程序。相关商标权仍归其权利人所有，MIT License 不额外授予 OpenAI 标志或商标的权利。
