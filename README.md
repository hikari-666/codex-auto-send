<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex Auto Send icon">
</p>

<h1 align="center">Codex Auto Send</h1>

<p align="center">
  Schedule one prepared draft in the Windows Codex desktop app.<br>
  A dark Chinese interface, a live countdown, and a single desktop shortcut.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ Download ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · WPF · MIT
</p>

---

## Install in four steps

1. [Download the ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip).
2. **Extract the entire ZIP** to a normal folder. Chinese characters and spaces in the folder path are supported.
3. Double-click **安装.cmd** inside the extracted folder. No administrator access, developer tools, or additional packages are required.
4. Double-click the new **codex全屏自动点击发送** desktop shortcut.

The installer uses Windows components already on the computer. It copies the application and its icon to <code>%LOCALAPPDATA%\CodexAutoSend</code>, detects the actual desktop location, and creates one shortcut with the custom icon. Reinstalling updates the same files and shortcut; it does not create another entry.

**Installation does not open a countdown or send a message.** Keep the installed support folder so the desktop shortcut continues to work.

## Use

1. Open Codex and prepare the draft you want to send. Leave a nonempty draft in **only one chat**.
2. Open the desktop shortcut. The date defaults to today. The time comes from the Codex **Usage reset countdown plus 1 minute**, rounded up to a whole minute.
3. Check the full target date and time, then click **开始倒计时** (“Start countdown”).
4. Keep Codex open and the computer **awake and unlocked** until the task finishes.

The five-hour window is normally used. If the weekly window is exhausted, its reset is used; if several windows are exhausted, the latest reset is used. Reading briefly brings Codex forward, opens Usage and hovers the quota row, then restores the cursor and closes the menu it opened. If the countdown cannot be read, the time stays blank with a request to enter it manually; no fixed delay is substituted.

Default targets that cross midnight, a month boundary, or New Year retain the correct future date. You can edit the day and time before starting. A manually selected time earlier today asks whether to use tomorrow.

During the countdown, click **重新填写** (“Edit again”) to revoke the old timer and unlock the existing inputs. Nothing sends until you start again. Click **取消** (“Cancel”) or close the window to exit. Once execution starts, wait for the result before closing. After the send operation is executed, the interface shows **“发送操作已执行，本次任务已结束。”** and one **关闭窗口** (“Close window”) button.

## What it preserves

| Area | Behavior |
| --- | --- |
| Interface | Dark Chinese window, shared app/desktop icon, countdown and progress |
| Retry policy | At most **2 rounds**, with **6 seconds** between rounds |
| Window checks | Restore Codex if minimized, maximize it, bring it forward, and verify the unlocked desktop |
| Draft selection | Bind the send button to its own editor; short messages are supported; stop if multiple chats contain drafts |
| Duplicate protection | Once a send call is attempted, do not send again or use Enter as a fallback |
| Timing protection | One running instance; cancel if the target was missed by more than **60 seconds** |

A locked or sleeping computer cannot perform the scheduled UI action. If the computer resumes more than 60 seconds late, the task is cancelled.

## Verified environment

| Component | Verified version |
| --- | --- |
| Windows | Windows 11 24H2 x64, build <code>26100.2605</code> |
| Windows PowerShell | <code>5.1.26100.2161</code> |
| Codex Windows package | <code>26.1201.5006.0</code> (new features) |

Other Windows and Codex versions have not been verified. The current UI recognition uses Codex editor containers named <code>ComposerLayoutBody-*</code> and <code>ProseMirror</code>. A Codex UI change may require updating these selectors; an unrecognized or ambiguous editor stops the action.

The original installed version, with package <code>26.1120.6357.0</code>, was confirmed by a real send in the owner's environment. Repository packaging checks use isolated installs, mocks and idle-window startup checks; they do not send chat drafts.

## Source and checks

The ready-to-run CMD is included in the ZIP. End users do not need to build it.

| Path | Purpose |
| --- | --- |
| <code>安装.cmd</code>, <code>install.ps1</code> | Double-click installer and per-user installation |
| <code>codex全屏自动点击发送.cmd</code> | Generated standalone application |
| <code>src/</code> | Existing sender logic and WPF interface |
| <code>assets/</code> | Bundled icon artwork, ICO and application mark |
| <code>tools/build.ps1</code> | Rebuild the standalone application from source |
| <code>tests/</code> | Date boundaries, sender decisions, installation and UI checks |

For development, run these commands from the repository folder in Windows PowerShell:

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\build.ps1
Get-ChildItem .\tests\test-*.ps1 | ForEach-Object {
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $_.FullName
    if ($LASTEXITCODE -ne 0) { throw "Check failed: $($_.Name)" }
}
~~~

Checks cover quota parsing, date boundaries, restore-before-inspection ordering, revoking a timer for editing, short and ambiguous drafts, the no-repeat policy, Chinese and space-containing paths, first installation, reinstalling, shortcut properties, and the single close button.

For a live minimized-window check with Codex open, run <code>powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\test-minimized-window.ps1 -Live</code>. It briefly minimizes and restores Codex, substitutes a synthetic empty editor, and sends nothing. The default test list skips this desktop-changing check.

## Third-party products

Codex, ChatGPT, and the CLI and tool bridges bundled with Codex App are OpenAI products. This repository is an individually maintained, **unofficial local adapter**. It does not bundle Codex App, its CLI, or OpenAI's tool-bridge implementations.

OpenAI products and other third-party components retain their own licenses and terms, independently of this repository's MIT License.

## Privacy

- The repository does not include local credentials, passwords, chat history, real task UUIDs, runtime logs, databases, or personal configuration.
- The program needs no API key and generates no random credentials. It does not read or save account passwords or Cookies, or copy Codex configuration.
- At runtime, it reads the current draft and Usage panel information into memory to locate the target editor and quota reset. This adapter does not upload draft text; any actual message is sent by the existing Codex application.
- Double-click installation makes no network requests and does not automatically send a message. The local status log, <code>%TEMP%\codex-send.log</code>, records times, status and character counts, not draft text.

## License

The existing [MIT License](LICENSE) covers this project's code only.

The bundled Codex/OpenAI mark identifies the supported application and comes from its installed assets. Trademark rights remain with their respective owner; the MIT License does not grant rights to OpenAI's marks or trademarks.
