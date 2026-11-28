# PhoneShot

A tiny Windows background tool: press a mouse side button and a screenshot of
the whole desktop is sent to your phone via a Telegram bot. It never opens,
hides, minimizes, or focuses any window, so it doesn't disturb the apps you're
using. A tray icon (next to the clock) lets you take a shot manually or exit.

## Setup

1. In Telegram, message **@BotFather**, send `/newbot`, and copy the token.
2. Open your new bot and send it any message (e.g. "hi").
3. Create **phoneshot-token.txt** next to the script and paste the token into it.
4. Run it to test:
   ```
   powershell -ExecutionPolicy Bypass -File .\PhoneShot.ps1
   ```
   Press the side button; the screenshot should arrive on your phone.
   The chat ID is detected once and cached in `phoneshot-chatid.txt`.

## Build a background .exe (optional)

```powershell
Install-Module ps2exe -Scope CurrentUser
Invoke-ps2exe .\PhoneShot.ps1 .\PhoneShot.exe -noConsole
```
Keep `phoneshot-token.txt` and `phoneshot-chatid.txt` in the same folder as the
.exe. To run at login, put a shortcut to the .exe in `shell:startup`.

## Settings

Edit the variables at the top of `PhoneShot.ps1`:

- `$Button` – `2` = upper side button, `1` = lower.
- `$BlockButton` – `$true` makes the button only take screenshots.
- `$PrimaryOnly` – `$true` captures only the main monitor.
- `$SaveDir` – where local copies are saved (`''` to disable).

## Notes

- `phoneshot-token.txt` and `phoneshot-chatid.txt` are gitignored — your token
  stays off GitHub. Keep the token private.
- Protected video (e.g. Netflix) and some fullscreen games come out black.
