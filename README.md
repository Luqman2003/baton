# Baton

A Mac menu bar app that passes your Magic Keyboard, Trackpad or Mouse between Macs without any need for a cable or reconnecting by hand.

## Why

I use one Magic Keyboard with a personal and a work laptop. Unlike my mouse, it
only remembers one Mac, so every switch meant plugging it in. Now I close one
laptop, wake the other, and start typing.

## How it works

- When a Mac sleeps, Baton unpairs your devices so they're free.
- When a Mac wakes, even at the lock screen, Baton pairs with them.
- While a Mac is awake without a device, Baton checks for it every 20 seconds, so it
  takes over when the other Mac sleeps.

A device connected to an awake Mac doesn't answer the other one, so the Macs
never need to talk to each other. Nothing is sent over the network.

## Setup

You need macOS 13 or later. On **both** Macs, install it with [Homebrew](https://brew.sh):

```bash
brew install luqman2003/baton/baton
brew services start baton
```

1. Allow Bluetooth when asked.
2. On the Mac that has the device, click the menu bar icon and pick it under
   **Add Device**. Then open its submenu and choose **Copy Address**.
3. On the other Mac, choose **Add Device > Enter Address** and paste it.

It starts at login. To update, run `brew upgrade baton`; macOS may ask for Bluetooth
access again. To uninstall, run `brew services stop baton && brew uninstall baton`.

<details>
<summary>Install without Homebrew</summary>

You need Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/Luqman2003/baton.git
cd baton
./install.sh
```

Turn on **Open at Login** in the menu. To update, run `git pull && ./install.sh`. To
uninstall, turn off **Open at Login**, quit Baton and delete it from `~/Applications`.

</details>

## What you can change

In the menu, separately on each Mac:

- Which devices Baton manages
- **Release When This Mac Sleeps**
- **Take When This Mac Wakes**
- **Keep Trying While Awake** (the 20-second check)
- **Open at Login** (with Homebrew, use `brew services` instead)

## What you can't

- **Touch ID** doesn't work after a switch. Type your password instead.
- **After a restart**, Baton can't run until you've logged in once.
- **A docked Mac with its lid closed** may not sleep. Sleep it or choose
  **Release** first.
- **Long gaps:** if a device was released a while ago, you may need to turn it off
  and on.
- The 20-second check and other timings are fixed.

## Supported devices

Baton is made for Magic Keyboards, Magic Trackpads and Magic Mice, and can manage
several at once. So far it's only been tested with a Magic Keyboard with Touch ID
(USB-C). If you try another, please open an issue and say how it went.

Other Bluetooth keyboards, trackpads and mice may work but aren't supported. Many
need a pairing button or a typed code, or use Bluetooth Low Energy, which Baton
can't handle.

Baton unpairs devices with a private macOS call, so a macOS update could break it.
Plugging in the cable always pairs a device again.

## License

MIT
