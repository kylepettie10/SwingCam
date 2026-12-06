# SwingCam

An iPhone app that records your golf swing in slow motion (120/240 fps) and saves it automatically.
Built entirely on Windows: GitHub Actions builds the app on a free cloud Mac, and Sideloadly installs it with a free Apple ID.

## Current milestone: 0 — prove the build pipeline

The app shows "Build pipeline works!", your device and iOS version, which slow-motion frame rates your camera supports, and a Debug Log screen.

## One-time setup

1. Create a free account at https://github.com
2. Install Git for Windows: https://git-scm.com/download/win
3. Install **iTunes** and **iCloud** from Apple's website (not the Microsoft Store versions).
4. Install Sideloadly: https://sideloadly.io
5. On GitHub, create a new **public** repository named `SwingCam`. Leave "Add a README" unchecked.

## Push the code to GitHub

Run these in this folder (replace `YOUR-USERNAME`):

```powershell
git init -b main
git add .
git commit -m "Milestone 0: build pipeline"
git remote add origin https://github.com/YOUR-USERNAME/SwingCam.git
git push -u origin main
```

Every push to `main` starts a build automatically.

## Download the app

1. On your repository's GitHub page, open the **Actions** tab and click the latest run.
2. When it shows a green check (about 5–10 minutes), scroll to **Artifacts** and download `SwingCam-buildN`.
3. Unzip the download to get `SwingCam-buildN.ipa`.

## Install on your iPhone

1. Plug the iPhone into the PC with a cable and tap **Trust** on the phone if asked.
2. Open Sideloadly, drag the `.ipa` onto it, enter your Apple ID, and click **Start**.
3. First time only:
   - iPhone: Settings → General → VPN & Device Management → tap your Apple ID → **Trust**.
   - iPhone: Settings → Privacy & Security → **Developer Mode** → on, then restart the phone.
4. Open SwingCam.

The app stops opening after 7 days. Re-install it with Sideloadly to reset the timer. Your saved videos are not affected.

## If a build fails

On the failed run's page, click the red step, copy the error lines, and paste them to Claude.
