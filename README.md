<p align="center">
  <img src="assets/codex-auto-send.png" width="112" alt="Codex Auto Send icon">
</p>

<h1 align="center">Codex Auto Send</h1>

<p align="center">
  One timer for all the drafts it can verify in the Windows Codex app.<br>
  A dark Chinese interface, live countdown, and a desktop shortcut.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a><br><br>
  <a href="https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip"><strong>↓ Download ZIP</strong></a>
  &nbsp;·&nbsp; Windows · Windows PowerShell 5.1 · MIT
</p>

> **New:** Schedule drafts across multiple chats or split panes with one click. The redesigned window puts the countdown, target time, and progress at the top. The app and desktop shortcut share the updated terminal-style icon.

## Install or upgrade

1. [Download the ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip) and extract it completely.
2. Double-click **安装.cmd**. No administrator rights, separate CLI, API key, or developer tools are required.
3. Open **codex全屏自动点击发送** from the desktop. The shortcut opens the scheduler; it does not start a timer.

**Requirements:** Windows with Windows PowerShell 5.1, and the signed-in Codex desktop app. This project has been checked on Windows 11 24H2 x64 (build <code>26100.2605</code>). The interface uses Windows Presentation Foundation (WPF).

**Upgrading?** Cancel any pending plan and close the sender before running the new installer. It updates the same shortcut and files in <code>%LOCALAPPDATA%\CodexAutoSend</code>. Recreate your plan after upgrading. Installation itself does not run the sender or send any messages.

## Schedule a batch

1. Open Codex and prepare the drafts you want to send. Starting a plan includes **all nonempty drafts the sender can verify**, so remove anything you want to keep unsent.
2. Open the scheduler, check its date and time, then click **开始倒计时** (“Start countdown”). Wait for **计划已就绪** (“Ready”) and check the draft count. The timer won't start if nothing can be verified.
3. Keep Codex open and the computer **awake and unlocked**. At the scheduled time the sender restores and brings Codex to the foreground, rechecks each target, and invokes the corresponding send button.
4. Click **重新填写** (“Edit again”) while counting down to revoke the plan and keep the date and time. During dispatch, **停止后续** (“Stop remaining”) prevents further send calls; it can't undo one that's already happened.

<p align="center">
  <img src="assets/sender-window-preview.png" width="640" alt="Codex Auto Send window showing a three-draft countdown with demonstration data">
  <br><sub>Countdown preview with demonstration data.</sub>
</p>

### What gets sent

- **Only drafts captured when the timer starts.** Later drafts aren't added. A draft that's changed, deleted, or no longer verifiable is skipped. To include changes, edit the plan and start again.
- **Separate chats remain separate**, even when their text matches. A provisional mirror of the same saved draft is counted once. Drafts tied to a visible split pane need that same pane to stay open. Don't rearrange panes or edit drafts during dispatch.
- **Random 3–5 second spacing** is scheduled from the previous send attempt. Switching chats, checking editors, or retrying a check can extend the gap. There are at most two check rounds per draft, six seconds apart. Once the send button has been called, it is not called again for that draft, even if the call failed.
- **Text only is verified.** Supported text includes short messages, plain URLs, headings, lists, quotes, and code blocks. Images and file attachments haven't been verified end to end; send those manually.

The result describes send-button calls, not delivery receipts. Check the corresponding chats for actual delivery. Locking the desktop or missing a scheduled attempt by more than 60 seconds stops the remaining batch.

## How the default time is set

The scheduler uses the **five-hour quota reset** unless the **weekly quota has zero remaining**. It adds one minute and rounds up to the next whole minute. Check the displayed target date when the reset is after midnight.

The sender first checks recent local quota events (up to 60 seconds old). If it can't verify those, it queries the Codex app's bundled CLI through the [App Server](https://developers.openai.com/codex/app-server) read-only <code>account/rateLimits/read</code> call over standard input/output, without a local listening port. Neither path brings Codex to the foreground. If no reset is available, enter the time yourself. A quota result won't overwrite a time you already typed.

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
| <code>src/codex-send.ps1</code>, <code>src/gui-front.ps1</code> | Draft checks, dispatch, and the WPF window |
| <code>assets/</code> | Icon source, desktop ICO, and artwork |
| <code>codex全屏自动点击发送.cmd</code> | Generated standalone launcher |
| <code>安装.cmd</code>, <code>install.ps1</code> | Per-user installer |
| <code>tests/</code> | Automated checks and optional desktop checks |

Synthetic tests cover multi-chat and split-pane drafts, identical text, edits, cancellation, pacing, and duplicate prevention. A separate Windows test window also exercised three button calls. These checks did not send real drafts. Codex UI changes can affect recognition; the sender skips or stops if it can't verify a target.

## Privacy and license

The installer works offline. The sender reads the local saved-draft map and chat index needed to match chats and text, keeps the plan in memory, and doesn't transmit draft contents itself. The Codex app performs any actual send. The local log at <code>%TEMP%\codex-send.log</code> records times, status, and counts, not draft bodies, titles, or thread IDs.

The official quota fallback uses Codex's existing sign-in. The adapter does not read or copy credential contents. The repository does not include private logs, account data, or draft records.

This is an **unofficial local utility**. The [MIT License](LICENSE) covers this project's code. Codex and the Codex/OpenAI mark belong to their respective owners. The logo identifies the supported app; the code license does not grant trademark rights.
