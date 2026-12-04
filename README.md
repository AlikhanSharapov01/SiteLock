<p align="center">
  <img src=".github/icon.png" width="128" height="128" alt="">
</p>

<h1 align="center">SiteLock</h1>

<p align="center">
  Password-protected site blocking for your browsers on macOS.<br>
  macOS 13+ · Apple silicon and Intel
</p>

## Install

```bash
curl -fsSL https://github.com/AlikhanSharapov01/SiteLock/releases/latest/download/SiteLock.zip -o /tmp/SiteLock.zip && rm -rf /Applications/SiteLock.app && ditto -x -k /tmp/SiteLock.zip /Applications && rm /tmp/SiteLock.zip && open /Applications/SiteLock.app
```

Click **Install** in the app and set your SiteLock password. Updates: **Check for Updates…** in the app.

## Use

- Choose the browsers to block in under **Browsers…**: Firefox, Chrome, Edge, Brave, Vivaldi, Chromium.
- `youtube.com` blocks YouTube and its subdomains; `www.youtube.com` leaves `music.youtube.com` open.
- Unblock a site for a set time; it is blocked again automatically.
- The menu bar icon shows the status, lists temporary unblocks with a **Re-block now** button, and can open SiteLock at login.
- Safari is blocked system-wide through /etc/hosts — see **Browsers…** for the limits.
- Blocking a site restarts the selected browsers so they load the new list; Firefox and Safari also restart when a site is unblocked. Browsers you had open reopen in the background.

## Uninstall

**Uninstall SiteLock…** in the app, or `sudo /Library/PrivilegedHelperTools/sitelockd uninstall`.

Anyone with admin rights can remove SiteLock; it is a barrier against impulse, not a lock against yourself.

Found a bug or have an idea? [Open an issue](https://github.com/AlikhanSharapov01/SiteLock/issues/new/choose) · [Contributing](.github/CONTRIBUTING.md)
