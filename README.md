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

> **Fixed: skipped sends after switching chats.** The old version only checked the editor visible at the deadline. The sender now identifies your draft before starting the countdown and checks the original chat and text again before sending.
>
> **Upgrading?** Cancel any old timer and close the sender. Download and extract the new ZIP, then double-click **安装.cmd**. The installer updates your existing shortcut. You don't need to uninstall, but you do need to schedule the draft again.

## Install in four steps

1. [Download the ZIP](https://github.com/hikari-666/codex-auto-send/archive/refs/heads/main.zip).
2. **Extract the entire ZIP** to a normal folder. Chinese characters and spaces in the folder path are supported.
3. Double-click **安装.cmd** inside the extracted folder. No administrator access, developer tools, or additional packages are required.
4. Double-click the new **codex全屏自动点击发送** desktop shortcut.

The installer uses Windows components already on the computer. It copies the application and its icon to <code>%LOCALAPPDATA%\CodexAutoSend</code>, detects the actual desktop location, and creates one shortcut with the custom icon. Reinstalling updates the same files and shortcut; it does not create another entry.

**Installation does not open a countdown or send a message.** Keep the installed support folder so the desktop shortcut continues to work.

## Use

1. Open Codex and prepare the draft you want to send. Leave a nonempty draft in **only one chat**.
2. Open the desktop shortcut. **Window initialization and a fresh background quota query run in parallel**, avoiding sequential startup waits. The date defaults to today; the time defaults to **the reset plus 1 minute**, rounded up to a whole minute.
3. Check the date and time, click **开始倒计时** (“Start countdown”), and wait for **计划已就绪** (“Ready”). If the app cannot identify a single text draft, it explains why and leaves the timer unarmed.
4. Keep Codex open and the computer **awake and unlocked** until the task finishes.

### What if the active chat changes?

Clicking **开始倒计时** does not bring Codex to the foreground. Once you see **计划已就绪** (“Ready”), check the message below it:

| Status in the Chinese interface | Can I switch chats? |
| --- | --- |
| **已定位唯一草稿** (Unique draft found) | Yes. The sender can use the thread ID to return to the chat, even if you switched away before starting. |
| **已绑定原聊天和草稿** (Chat and draft matched) | Yes, but keep the original window and sidebar entry available. The sender needs that entry to return. |
| **已绑定当前输入框** (Current editor only) | Stay in the original chat. The sender can only verify that editor. |

At the deadline the sender restores and maximizes Codex, then brings it to the foreground. If another chat has an empty editor, the sender tries to return to the original chat. It checks the draft fingerprint and send button without opening chats one by one or pasting text. It uses Windows UI Automation, not button colors.

**Edited your draft?** Click **重新填写** (“Edit again”) and restart the timer. Multiple drafts, changed text or an uncertain match stop the task. The sender never substitutes another chat's draft. If it cannot locate a draft at startup, open the target chat, keep only one text draft and try again.

### Quota selection

- **Use the five-hour reset by default.**
- **Use the weekly reset only when the weekly allowance has zero remaining.** If both windows are exhausted, still use the weekly reset, not whichever reset is later.
- Identify windows by their reported duration: **300 minutes** for five hours and **10080 minutes** for the weekly limit. Never infer their identity from menu order or primary/secondary position.

### Two read paths, no resident helper

1. **Local fast path:** extract complete quota events written by Codex within the last **60 seconds**. Validate the five-hour/weekly identity, sign-in file modification time, reset deadlines and consistency. Valid local data fills the time without starting a CLI or making a network request.
2. **Official fallback:** if local observations are missing, stale, incomplete, conflicting or unsafe to use, query the installed Codex CLI's [official read-only API](https://developers.openai.com/codex/app-server) once. If no valid result is available, request manual entry instead of guessing.

Lookup overlaps window initialization, and ready results are applied promptly. **It does not restore or foreground Codex, open Usage, or move the pointer.** Codex may remain minimized; restoration and foregrounding happen only when the scheduled send begins.

No additional quota cache, startup entry or resident process is created. Closing the window ends its background tasks. The official fallback still depends on network latency; instant results are not guaranteed in every situation.

You can type while loading; results do not overwrite manual edits. The start button becomes available when the read finishes. If the interface is unavailable, signed out or timed out, the time remains blank for manual entry. There is no menu fallback or invented fixed delay.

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
| Codex Windows package | <code>26.1201.5006.0</code>; <code>26.1209.2770.0</code> (read-only background draft lookup and window restoration) |
| Bundled Codex CLI | <code>0.174.0-alpha.17</code> (read-only quota API) |

Background reading requires an installed, signed-in Codex app whose bundled CLI supports <code>account/rateLimits/read</code>. No separate CLI installation or API key is needed. Other Windows and Codex versions have not been verified. The current send UI recognition uses Codex editor containers named <code>ComposerLayoutBody-*</code> and <code>ProseMirror</code>. A Codex UI change may require updating these selectors; an unrecognized or ambiguous editor stops the action.

Isolated light and dark windows covered chat switches before and after starting a plan. The checks did not launch real thread links or send personal drafts.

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

Checks cover exact five-hour/weekly selection, structured quota responses, BOM-free UTF-8 pipe framing, overlapping initialization and lookup, background cleanup on close or window construction failure, preserving manual edits, date boundaries, restore-before-inspection ordering, revoking a timer for editing, short drafts, provisional draft mirrors, background chat lookup, edited or ambiguous drafts, the no-repeat policy, Chinese and space-containing paths, first installation, reinstalling, shortcut properties, and the single close button. Protocol tests use a local synthetic CLI, without accessing a real account or sending drafts.

For a live minimized-window check with Codex open, run <code>powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\test-minimized-window.ps1 -Live</code>. It briefly minimizes and restores Codex, substitutes a synthetic empty editor, and sends nothing. The default test list skips this desktop-changing check.

## Third-party products

Codex, ChatGPT, and the CLI and tool bridges bundled with Codex App are OpenAI products. This repository is an individually maintained, **unofficial local adapter**. It does not bundle Codex App, its CLI, or OpenAI's tool-bridge implementations.

OpenAI products and other third-party components retain their own licenses and terms, independently of this repository's MIT License.

## Privacy

- The repository does not include local credentials, passwords, chat history, real task UUIDs, runtime logs, databases, or personal configuration.
- The program needs no API key and generates no random credentials. The fast path checks only sign-in file existence and modification time, without opening credential contents. Adapter code does not copy or save credentials, passwords, Cookies or Codex configuration. The fallback uses the official CLI's existing local sign-in.
- The local fast path extracts quota duration, usage, reset and observation time from session files; other contents are not displayed, copied or saved. This adapter does not upload draft text; any actual message is sent by the existing Codex application.
- When arming and executing a plan, the sender uses Windows' built-in SQLite library to read only the <code>composer-prompt-drafts-v2</code> setting from Codex's local <code>.codex-global-state.sqlite</code>. It looks up the corresponding title in <code>session_index.jsonl</code>. Without an index it relies on verifiable UI elements. The plan retains thread and editor identifiers, title and draft fingerprint in memory only. It does not save drafts, databases or chat links.
- Double-click installation makes no network requests and does not automatically send a message. The local status log, <code>%TEMP%\codex-send.log</code>, records times, status and character counts, not draft text, fingerprints, titles or thread IDs.

## License

The existing [MIT License](LICENSE) covers this project's code only.

The bundled Codex/OpenAI mark identifies the supported application and comes from its installed assets. Trademark rights remain with their respective owner; the MIT License does not grant rights to OpenAI's marks or trademarks.
