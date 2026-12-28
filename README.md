<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex Auto Send icon">
</p>

<h1 align="center">Codex Auto Send</h1>

<p align="center">
  Set a time, keep writing, and send the latest drafts across your Codex chats on Windows.<br>
  Liquid glass · Automatic system theme · Live countdown · Double-click installer
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ Download ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · MIT
</p>

<p align="center">
  <img src="assets/sender-window-preview.png" width="620" alt="Dark ice-blue glass scheduler with transparent application icon and streamlined header">
  <br><img src="assets/sender-window-preview-light.png" width="620" alt="Light ice-blue glass scheduler with matching layout and glass controls">
  <br><sub>New Year's Eve example rendered on Windows. At 22:30 on December 31, the January 1 target of 01:30 is three hours away.</sub>
</p>

> **You can start with an empty composer.** Add or edit drafts while the timer runs. At the deadline, the sender picks up new drafts, uses the latest text, and skips cleared drafts. No restart or per-chat confirmation needed.

## Install or upgrade

1. [Download the ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip) and extract it completely.
2. Double-click **安装.cmd**. No administrator rights, separate CLI, API key, or developer tools are required.
3. Open **codex全屏自动点击发送** from the desktop. The shortcut opens the scheduler; it does not start a timer.

**Requirements**  Windows, Windows PowerShell 5.1, and the signed-in Codex desktop app. The interface uses WPF. Window restoration, maximization, and foreground focus were tested with Windows 11 24H2 x64 (build <code>26100.2605</code>) and Codex <code>26.1215.2850.0</code>.

**Upgrading?** Let any current plan finish or cancel it, close the old window, and double-click the new **安装.cmd**. It updates the files in <code>%LOCALAPPDATA%\CodexAutoSend</code> and reuses the desktop shortcut. Installation never starts a timer or sends messages.

## Schedule a batch

1. Open the desktop shortcut, set the date and time, and click **开始倒计时** (Start countdown). Starting the timer saves the time without reading drafts or switching chats.
2. Keep writing in Codex. **Every nonempty draft the sender can locate at the deadline is eligible**, including drafts in other chats and split panes. Move anything you want to keep unsent out of the composers before then.
3. Keep Codex open and the computer **awake and unlocked**. When the timer expires, the sender restores, maximizes, and brings Codex to the foreground. It invokes each composer's Send button in turn. If there are no drafts, it finishes without sending.
4. During the countdown, click **取消** (Cancel) or close the window to cancel. **重新填写** (Edit time) cancels the plan and keeps your entries. Once dispatch begins, **停止后续** (Stop remaining) prevents further calls. It can't undo a previous send.

### What gets sent

- **The sender finds chats once, at the deadline.** A draft written at 21:59 is included in a 22:00 batch. Each chat uses the text in its composer when its turn comes. New chats added after dispatch begins wait for a future batch.
- **Identical text in separate chats is sent separately.** A temporary mirror of a saved draft counts once. Keep the pane layout stable during dispatch and avoid switching windows. Chats or editors that can't be located are skipped. If the local draft index is unreadable, the sender processes only visible composers and shows a warning.
- **Send attempts are spaced 3–5 seconds apart at random.** Navigation and waiting for a button can take longer. The sender checks each target at most twice, six seconds apart. It never retries an attempted send or falls back to the Enter key.
- **Tested with text drafts**, including short messages, plain URLs, headings, lists, quotes, and code blocks. Image and file upload status is unverified. A draft containing text may send its attachments as well.

The result describes send-button calls, not delivery receipts. Check the corresponding chats for actual delivery. Locking the desktop or missing a scheduled attempt by more than 60 seconds stops the remaining batch.

## How the default time is set

The scheduler uses the **five-hour quota reset** unless the **weekly quota has zero remaining**. It adds one minute and rounds up to the next whole minute.

The clock at the top right shows **local time**. The **send date** (发送日期) and **send time** (发送时间) both follow the scheduled target, including changes of day, month, and year. Editing only the time keeps the selected date. The target preview updates as you edit.

If you enter a time that has already passed today, the app asks whether to use tomorrow when you start. Confirming updates both the date field and the countdown. Choosing **Edit** (重新填写) keeps that confirmed date.

The sender first checks recent local quota events (up to 60 seconds old). If it can't verify those, it queries the Codex app's bundled CLI through the [App Server](https://developers.openai.com/codex/app-server) read-only <code>account/rateLimits/read</code> call over standard input/output, without a local listening port. Neither path brings Codex to the foreground. If no reset is available, enter the time yourself. The background lookup only fills fields you haven't edited.

## Liquid glass

The original translucent paper plane and its starlit trail sit over pearl-blue and mint ribbons. The application icon has a transparent outer background, including the desktop ICO. The primary actions use a translucent gradient with separately rendered refracting rims and pointer highlights, instead of covering the glass with an opaque color. The light and dark appearances automatically follow the Windows app theme, without a theme selector. Changes in Windows appearance update the existing window without restarting a countdown or altering inputs. Earlier manual appearance preferences are no longer used. On narrow displays the plane scales uniformly; short displays scroll to keep actions reachable.

- The effect samples only the app’s decorative background. It never captures the desktop, chats, or other windows.
- Static layouts reuse the same rendered image. Turning off Windows animations also turns off pointer tracking.
- High contrast mode or an unavailable renderer selects the static interface. No separate .NET SDK, NuGet package, or graphics tools are required.

To recreate both screenshots from the bundled interface on Windows, run `powershell.exe -NoProfile -STA -File tools/render-preview.ps1 -Theme Dark` and the same command with `-Theme Light`. Use `-Phase Idle` for the start-button state. These fixed off-screen samples do not query quota, read drafts, or schedule a send. `tools/render-icon.ps1` regenerates the transparent PNG and seven-size ICO from the same WPF vector.

## Source and verification

The ZIP includes the ready-to-run launcher. For development, open **Windows PowerShell 5.1** in the repository root with trusted local scripts enabled:

~~~powershell
powershell.exe -NoProfile -File .\tools\build.ps1
Get-ChildItem .\tests\test-*.ps1 |
    Where-Object { $_.Name -notin 'test-installed-launch.ps1', 'test-minimized-window.ps1' } |
    ForEach-Object {
        powershell.exe -NoProfile -STA -File $_.FullName
        if ($LASTEXITCODE -ne 0) { throw "Check failed: $($_.Name)" }
    }
~~~

| Path | Purpose |
| --- | --- |
| <code>src/codex-send.ps1</code>, <code>src/gui-front.ps1</code> | Draft discovery, dispatch, and the WPF window |
| <code>src/liquid-glass.cs</code> | Refraction, pointer highlights, and title bar colors embedded in the launcher at build time |
| <code>assets/</code> | Icon source, desktop ICO, and artwork |
| <code>codex全屏自动点击发送.cmd</code> | Generated standalone launcher |
| <code>安装.cmd</code>, <code>install.ps1</code> | Per-user installer |
| <code>tests/</code> | Automated checks and optional desktop checks |

UI tests cover the minimum, default, and large window sizes, glass layers, static fallback, midnight and year-end rollovers, rescheduling, and the single close button on completion. Shortcut launch and clean exit were checked with offline quota data.

Synthetic tests cover scheduling before writing, additions and deletions during the countdown, edits between sends, multiple chats and panes, identical text, cancellation, pacing, and duplicate prevention. In an isolated Windows test window, one of four composers was cleared. The other three buttons were each invoked once, 4.92 and 3.73 seconds apart. Only window management was tested on the real Codex app. No real drafts were read or sent. Codex UI updates may affect editor and button recognition.

## Privacy and license

The installer works offline. During the countdown, the sender keeps the scheduled time in memory. At the deadline it reads the local draft map and chat index in read-only mode to locate chats and remove duplicate records. Codex performs the sends. The local log at <code>%TEMP%\codex-send.log</code> records times, status, and counts. It excludes draft text, titles, and thread IDs.

Quota lookup uses the existing Codex sign-in. The sender does not read or copy credential contents. This repository excludes local credentials, passwords, chats, real task IDs, runtime logs, state databases, and personal settings.

The glass layers, backdrop sampling, and edge refraction are adapted from [LiquidGlass.WPF](https://github.com/OutoriNemuri/LiquidGlass.WPF/tree/e85082fccd38e9732230ec06054328fdad0e8fc4) by Outori Nemuri. The adapted [source and MIT notice](src/liquid-glass.cs) are also embedded in the standalone CMD.

This is a personally maintained, **unofficial local utility**. Codex, ChatGPT, the CLI bundled with Codex App, and its tool bridge are OpenAI products. None of their implementations ship here. Their licenses and terms are separate from this project's [MIT License](LICENSE). Codex and OpenAI marks belong to their respective owners. The code license grants no trademark rights.
